import Foundation
import Observation

/// One capture on disk:
///   Documents/Captures/<id>/Images/      HEIC photos with LiDAR depth + gravity (from ObjectCaptureSession)
///   Documents/Captures/<id>/capture.json device report and capture stats
///   Documents/Captures/<id>/model.usdz   only after "Build on iPhone"
///   Library/Caches/Checkpoints/<id>/     session checkpoint (speeds up on-device reconstruction; not shared)
struct Capture: Identifiable, Hashable {
    let id: String
    let folder: URL

    var imagesDir: URL { folder.appendingPathComponent("Images", isDirectory: true) }
    var metadataURL: URL { folder.appendingPathComponent("capture.json") }
    var modelURL: URL { folder.appendingPathComponent("model.usdz") }
    /// Lit product shot from the web viewer (Lighting screen, or synced from the Mac's bench).
    var thumbnailURL: URL { folder.appendingPathComponent("thumbnail.png") }
    var hasThumbnail: Bool { FileManager.default.fileExists(atPath: thumbnailURL.path) }
    var checkpointDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Checkpoints/\(id)", isDirectory: true)
    }

    var imageCount: Int {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path)) ?? []
        return files.filter { $0.lowercased().hasSuffix(".heic") }.count
    }
    var hasModel: Bool { FileManager.default.fileExists(atPath: modelURL.path) }
    var modelBytes: Int { (try? FileManager.default.attributesOfItem(atPath: modelURL.path)[.size] as? Int) ?? 0 }

    /// First photo, for the scan's thumbnail.
    var firstPhotoURL: URL? {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path)) ?? []
        return files.filter { $0.lowercased().hasSuffix(".heic") }.min().map { imagesDir.appendingPathComponent($0) }
    }

    /// "19 Nov, 16:42" from the folder name; falls back to the raw id.
    var title: String {
        let parser = DateFormatter()
        parser.dateFormat = "'Capture-'yyyy-MM-dd-HHmmss"
        guard let date = parser.date(from: id) else { return id }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// Metadata saved next to the photos so the Mac pipeline (and routing.js) know what captured them.
struct CaptureMetadata: Codable {
    var createdAt: Date
    var app: String
    var device: DeviceReport
    var shots: Int
    var passes: Int
    var onDevice: OnDeviceResult?
    /// true while capturing; still set if the app died before the photos finished saving.
    var interrupted: Bool?
    /// Last time the model was sent to the studio Mac over Wi-Fi (temporary, see MacUpload).
    var sentToMac: Date?
    /// Product name the seller gave it; becomes the viewer's product name on the Mac.
    var name: String?
    /// Web viewer lighting chosen in the app; nil means the viewer's default (Studio).
    var lighting: Lighting?
    /// Every iPhone build attempt with its settings and rating, to find the best settings.
    var builds: [BuildRecord]?
    /// Whether over-capture was on for this capture (extra photos for Mac builds); nil on captures
    /// made before it could be switched off, which all had it on.
    var overCapture: Bool?

    /// The ⋯ menu's Over-capture switch; on unless turned off. Read when a capture starts.
    static let overCaptureKey = "overCapture"
    static var overCaptureEnabled: Bool {
        UserDefaults.standard.object(forKey: overCaptureKey) as? Bool ?? true
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "ScanForgeCapture \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    struct OnDeviceResult: Codable {
        var seconds: Int
        var bytes: Int
    }
}

@MainActor
@Observable
final class CaptureStore {
    private(set) var captures: [Capture] = []

    private let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Captures", isDirectory: true)

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        captures = names.sorted(by: >).map { Capture(id: $0, folder: root.appendingPathComponent($0, isDirectory: true)) }
    }

    /// New empty capture folder, named by time so captures sort newest first.
    func makeCapture() throws -> Capture {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let id = "Capture-\(formatter.string(from: Date()))"
        let capture = Capture(id: id, folder: root.appendingPathComponent(id, isDirectory: true))
        try FileManager.default.createDirectory(at: capture.imagesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: capture.checkpointDir, withIntermediateDirectories: true)
        return capture
    }

    func delete(_ capture: Capture) {
        Diagnostics.shared.log("delete", ["id": capture.id])
        try? FileManager.default.removeItem(at: capture.folder)
        try? FileManager.default.removeItem(at: capture.checkpointDir)
        reload()
    }

    /// Remove only model.usdz; the photos stay, so the capture goes back to the scans list.
    func deleteModel(of capture: Capture) {
        Diagnostics.shared.log("deleteModel", ["id": capture.id])
        try? FileManager.default.removeItem(at: capture.modelURL)
        try? FileManager.default.removeItem(at: capture.thumbnailURL)
        reload()
    }

    /// The seller's name for it, or the capture date.
    func displayName(for capture: Capture) -> String {
        metadata(for: capture)?.name ?? capture.title
    }

    /// Save a product name (empty clears it). Captures cut short before capture.json was written
    /// get a minimal one so the name has somewhere to live.
    func rename(_ capture: Capture, to name: String) throws {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        var metadata = metadata(for: capture) ?? CaptureMetadata(
            createdAt: Date(), app: CaptureMetadata.appVersion, device: .current(),
            shots: capture.imageCount, passes: 1, onDevice: nil, interrupted: true)
        metadata.name = trimmed.isEmpty ? nil : trimmed
        try save(metadata, for: capture)
        Diagnostics.shared.log("rename", ["id": capture.id, "name": trimmed])
        reload()
    }

    /// capture.json, or a minimal one for captures cut short before it was written.
    func metadataOrNew(for capture: Capture) -> CaptureMetadata {
        metadata(for: capture) ?? CaptureMetadata(
            createdAt: Date(), app: CaptureMetadata.appVersion, device: .current(),
            shots: capture.imageCount, passes: 1, onDevice: nil, interrupted: true)
    }

    /// Add a build attempt to the capture's history.
    func record(_ build: BuildRecord, for capture: Capture) {
        var metadata = metadataOrNew(for: capture)
        metadata.builds = (metadata.builds ?? []) + [build]
        try? save(metadata, for: capture)
    }

    /// Rate the capture's latest build (+1 good, -1 bad, nil clears).
    func rateLatestBuild(of capture: Capture, _ rating: Int?) {
        var metadata = metadataOrNew(for: capture)
        guard var builds = metadata.builds, !builds.isEmpty else { return }
        builds[builds.count - 1].rating = rating
        metadata.builds = builds
        try? save(metadata, for: capture)
        Diagnostics.shared.log("rateBuild", ["id": capture.id, "rating": "\(rating ?? 0)"])
        reload()
    }

    /// Save the lighting (standard lighting is stored as none, like on the bench).
    func setLighting(_ lighting: Lighting, for capture: Capture) throws {
        var metadata = metadata(for: capture) ?? CaptureMetadata(
            createdAt: Date(), app: CaptureMetadata.appVersion, device: .current(),
            shots: capture.imageCount, passes: 1, onDevice: nil, interrupted: true)
        metadata.lighting = lighting == .standard ? nil : lighting
        try save(metadata, for: capture)
        Diagnostics.shared.log("lighting", ["id": capture.id, "lighting": lighting.json])
    }

    func metadata(for capture: Capture) -> CaptureMetadata? {
        guard let data = try? Data(contentsOf: capture.metadataURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CaptureMetadata.self, from: data)
    }

    func save(_ metadata: CaptureMetadata, for capture: Capture) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(metadata).write(to: capture.metadataURL)
    }

    /// Zip the capture folder for AirDrop/Files.
    nonisolated func zip(_ capture: Capture) throws -> URL {
        try Self.zip(folder: capture.folder, name: capture.id)
    }

    /// NSFileCoordinator's .forUploading zips directories.
    nonisolated static func zip(folder: URL, name: String) throws -> URL {
        var coordinatorError: NSError?
        var result: Result<URL, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinatorError) { zipped in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).zip")
            try? FileManager.default.removeItem(at: dest)
            result = Result { try FileManager.default.copyItem(at: zipped, to: dest); return dest }
        }
        if let coordinatorError { throw coordinatorError }
        return try result.get()
    }
}
