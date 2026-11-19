import ARKit
import RealityKit
import SwiftUI  // ObjectCaptureSession comes from RealityKit's SwiftUI overlay
import UIKit

/// Capability report with the fields `deviceCapability()` in pipeline/worker/src/routing.js reads.
struct DeviceReport: Codable {
    var platform = "ios"
    var model: String
    var osVersion: String
    var osMajor: Int
    var hasLiDAR: Bool
    var supportsObjectCapture: Bool
    var thermalState: String
    var batteryLevel: Double?
    var charging: Bool
    var freeStorageMB: Int?

    @MainActor
    static func current() -> DeviceReport {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let battery = device.batteryLevel  // -1 when unknown

        let free = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage

        return DeviceReport(
            model: modelIdentifier(),
            osVersion: device.systemVersion,
            osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            hasLiDAR: ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
            supportsObjectCapture: ObjectCaptureSession.isSupported,
            thermalState: thermalStateName(ProcessInfo.processInfo.thermalState),
            batteryLevel: battery < 0 ? nil : Double(battery),
            charging: device.batteryState == .charging || device.batteryState == .full,
            freeStorageMB: free.map { Int($0 / 1_000_000) }
        )
    }

    /// Hardware identifier such as "iPhone16,1".
    private static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}
