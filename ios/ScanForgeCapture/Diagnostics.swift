import Foundation
import MetricKit
import OSLog
import UIKit

/// Crash and error tracking that stays on the phone (no third-party service):
///   Documents/Diagnostics/app.log            JSON lines: launches, capture and build steps, errors,
///                                            memory and heat warnings, going to the background
///   Documents/Diagnostics/activity.json      what the app is in the middle of (capture, build); if it is
///                                            still there at the next launch, the app died during it
///   Documents/Diagnostics/diagnostic-*.json  Apple's crash and hang reports (MetricKit) with call stacks,
///                                            delivered on a later launch
/// Shared from the app's ⋯ menu, or pulled over USB:
///   xcrun devicectl device copy from --device <udid> --domain-type appDataContainer
///     --domain-identifier com.jesse.scanforge.capture --source Documents/Diagnostics --destination <dir>
final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()

    enum Level: String { case info, error, fault }

    struct Activity: Codable {
        var name: String
        var started: Date
        var details: [String: String]
    }

    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Diagnostics", isDirectory: true)

    /// Set at launch when the previous run died in the middle of a capture or build.
    private(set) var interruptedActivity: Activity?

    private var logURL: URL { folder.appendingPathComponent("app.log") }
    private var activityURL: URL { folder.appendingPathComponent("activity.json") }
    private let queue = DispatchQueue(label: "com.jesse.scanforge.capture.diagnostics")
    private let osLog = Logger(subsystem: "com.jesse.scanforge.capture", category: "diagnostics")
    private let maxLogBytes = 1_000_000

    /// Call once at launch, before anything else logs.
    func start() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: activityURL), let activity = try? Self.decoder.decode(Activity.self, from: data) {
            interruptedActivity = activity
            try? FileManager.default.removeItem(at: activityURL)
        }

        let info = Bundle.main.infoDictionary
        log("launch", [
            "app": "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "model": DeviceReport.modelIdentifier(),
            "thermal": DeviceReport.thermalStateName(ProcessInfo.processInfo.thermalState),
        ])
        if let activity = interruptedActivity {
            var fields = activity.details
            fields["started"] = Self.timestamp.string(from: activity.started)
            log("previousRunEndedDuring.\(activity.name)", fields, level: .fault)
        }

        // Objective-C exceptions (UIKit/RealityKit misuse). Swift traps and signals can't be handled
        // safely in-process; MetricKit reports those on a later launch.
        NSSetUncaughtExceptionHandler { exception in
            Diagnostics.shared.writeNow(Diagnostics.shared.line("uncaughtException", [
                "name": exception.name.rawValue,
                "reason": exception.reason ?? "",
                "stack": exception.callStackSymbols.prefix(40).joined(separator: "\n"),
            ], .fault))
        }

        MXMetricManager.shared.add(self)

        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
            Diagnostics.shared.log("memoryWarning", ["footprintMB": Self.memoryFootprintMB()], level: .error)
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            let state = ProcessInfo.processInfo.thermalState
            Diagnostics.shared.log("thermalState", ["state": DeviceReport.thermalStateName(state)],
                                   level: state.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? .error : .info)
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            Diagnostics.shared.log("background")
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in
            Diagnostics.shared.log("foreground")
        }
    }

    // MARK: - Logging

    func log(_ event: String, _ fields: [String: String] = [:], level: Level = .info) {
        let text = fields.isEmpty ? event : "\(event) \(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))"
        switch level {
        case .info: osLog.info("\(text, privacy: .public)")
        case .error: osLog.error("\(text, privacy: .public)")
        case .fault: osLog.fault("\(text, privacy: .public)")
        }
        let line = line(event, fields, level)
        queue.async { self.append(line) }
    }

    func error(_ event: String, _ error: Error, _ fields: [String: String] = [:]) {
        var fields = fields
        fields["error"] = error.localizedDescription
        fields["detail"] = String(describing: error)
        log(event, fields, level: .error)
    }

    // MARK: - Activities

    /// Mark the start of something that must not be cut short. Written synchronously so it is on
    /// disk even if the app dies straight after.
    func begin(_ name: String, _ details: [String: String] = [:]) {
        var details = details
        details["thermal"] = DeviceReport.thermalStateName(ProcessInfo.processInfo.thermalState)
        details["footprintMB"] = Self.memoryFootprintMB()
        let activity = Activity(name: name, started: Date(), details: details)
        queue.sync {
            try? Self.encoder.encode(activity).write(to: activityURL, options: .atomic)
        }
        log("\(name).begin", details)
    }

    func end(_ name: String, _ fields: [String: String] = [:], level: Level = .info) {
        queue.sync {
            try? FileManager.default.removeItem(at: activityURL)
        }
        log("\(name).end", fields, level: level)
    }

    func clearInterruptedActivity() {
        interruptedActivity = nil
    }

    // MARK: - MetricKit

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let name = "diagnostic-\(Self.fileStamp.string(from: payload.timeStampEnd)).json"
            try? payload.jsonRepresentation().write(to: folder.appendingPathComponent(name))
            for crash in payload.crashDiagnostics ?? [] {
                var fields = [
                    "file": name,
                    "appVersion": crash.applicationVersion,
                    "exceptionType": crash.exceptionType?.stringValue ?? "",
                    "exceptionCode": crash.exceptionCode?.stringValue ?? "",
                    "signal": crash.signal?.stringValue ?? "",
                    "terminationReason": crash.terminationReason ?? "",
                ]
                if let reason = crash.exceptionReason {
                    fields["exceptionReason"] = "\(reason.exceptionName): \(reason.composedMessage)"
                }
                log("crashReport", fields, level: .fault)
            }
            for hang in payload.hangDiagnostics ?? [] {
                log("hangReport", ["file": name, "duration": "\(hang.hangDuration)"], level: .error)
            }
            for exception in payload.cpuExceptionDiagnostics ?? [] {
                log("cpuReport", ["file": name, "cpuTime": "\(exception.totalCPUTime)"], level: .error)
            }
            for exception in payload.diskWriteExceptionDiagnostics ?? [] {
                log("diskWriteReport", ["file": name, "written": "\(exception.totalWritesCaused)"], level: .error)
            }
        }
    }

    // MARK: - Files

    private func line(_ event: String, _ fields: [String: String], _ level: Level) -> Data {
        var entry: [String: String] = fields
        entry["t"] = Self.timestamp.string(from: Date())
        entry["level"] = level.rawValue
        entry["event"] = event
        var data = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])) ?? Data()
        data.append(0x0A)
        return data
    }

    private func append(_ line: Data) {
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: logURL.path)[.size] as? Int, size > maxLogBytes {
            let previous = folder.appendingPathComponent("app.1.log")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: logURL, to: previous)
        }
        writeNow(line)
    }

    /// Append without going through the queue; used by the exception handler, which may run on any thread.
    private func writeNow(_ line: Data) {
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: logURL)
        }
    }

    private static func memoryFootprintMB() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? "\(info.phys_footprint / 1_000_000)" : "?"
    }

    private static let timestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let fileStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
