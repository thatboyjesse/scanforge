import Foundation

/// TEMPORARY: send captures to the Mac over Wi-Fi, until real uploads (Supabase storage + queue)
/// exist. The Mac side is the web/ test bench (`npm run dev` in web/): POST /api/uploads takes a
/// zip, runs the pipeline on it, and the result shows up at http://<mac>:3000. The address is
/// typed once in the app (the bench home page shows it).
enum MacUpload {
    enum Content: String {
        /// A model built on the phone (model.usdz + capture.json, a few MB): the Mac only cleans it up.
        case model
        /// The photos of a scan not built yet (Images/ + capture.json, ~100 MB): the Mac builds it at
        /// higher quality than the phone can.
        case photos
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    private static let addressKey = "macAddress"

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: addressKey) }
    }

    /// "192.168.1.239:3000" or a full URL.
    static func baseURL(_ address: String = address) -> URL? {
        let trimmed = address.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed.contains("://") ? trimmed : "http://\(trimmed)")
    }

    /// The Mac address in a scanned QR code: the bench's `scanforge://mac?address=192.168.1.239:3000`,
    /// or any http link to the bench (the viewer QR works too). Nil if it isn't one of ours.
    static func address(fromQR text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        switch url.scheme {
        case "scanforge":
            guard url.host() == "mac",
                  let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                      .queryItems?.first(where: { $0.name == "address" })?.value,
                  baseURL(value) != nil
            else { return nil }
            return value
        case "http", "https":
            guard let host = url.host() else { return nil }
            return url.port.map { "\(host):\($0)" } ?? host
        default:
            return nil
        }
    }

    /// What the Mac is doing with an upload: state is processing, done, qc-failed or failed; while
    /// processing, `stage` and `progress` (0...1) come from the pipeline's log.
    struct RemoteStatus: Decodable {
        let id: String
        let state: String
        let stage: String?
        let progress: Double?
    }

    static func status(of id: String) async throws -> RemoteStatus? {
        guard let base = baseURL() else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("api/uploads"))
        request.timeoutInterval = 6
        let (data, response) = try await send(request, to: base)
        try check(response, data)
        struct List: Decodable { let uploads: [RemoteStatus] }
        return try JSONDecoder().decode(List.self, from: data).uploads.first { $0.id == id }
    }

    /// The shopper-facing viewer page for a capture on the Mac (embed layout: just the model).
    static func viewerURL(for capture: Capture) -> URL? {
        guard let base = baseURL() else { return nil }
        var components = URLComponents(url: base.appendingPathComponent("viewer/index.html"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "manifest", value: "/files/output/\(capture.id)/manifest.json"),
            URLQueryItem(name: "embed", value: "1"),
        ]
        return components.url
    }

    /// Whether the Mac has finished this capture (its manifest exists in output/).
    static func isOnMac(_ capture: Capture) async throws -> Bool {
        guard let base = baseURL() else { throw Failure(errorDescription: "Set the Mac's address first (⋯ → Mac address).") }
        var request = URLRequest(url: base.appendingPathComponent("files/output/\(capture.id)/manifest.json"))
        request.timeoutInterval = 6
        let (_, response) = try await send(request, to: base)
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Save lighting on the Mac's copy; standard lighting is sent as null (the viewer's default).
    static func setLighting(_ lighting: Lighting, for capture: Capture) async throws {
        guard let base = baseURL() else { return }
        struct Body: Encodable {
            let lighting: Lighting?
            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                if let lighting { try container.encode(lighting, forKey: .lighting) } else { try container.encodeNil(forKey: .lighting) }
            }
            enum CodingKeys: CodingKey { case lighting }
        }
        var request = URLRequest(url: base.appendingPathComponent("api/scans/output/\(capture.id)"))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(lighting: lighting == .standard ? nil : lighting))
        request.timeoutInterval = 10
        let (data, response) = try await send(request, to: base)
        try check(response, data)
    }

    /// Rename a capture already sent to the Mac (its bench copy in output/<id>/).
    static func rename(_ capture: Capture, to name: String) async throws {
        guard let base = baseURL() else { return }
        var request = URLRequest(url: base.appendingPathComponent("api/scans/output/\(capture.id)"))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["name": name])
        request.timeoutInterval = 10
        let (data, response) = try await send(request, to: base)
        try check(response, data)
    }

    /// "Test connection": returns the Mac's name.
    static func ping(_ address: String) async throws -> String {
        guard let base = baseURL(address) else { throw Failure(errorDescription: "Enter the Mac's address first.") }
        var request = URLRequest(url: base.appendingPathComponent("api/uploads"))
        request.timeoutInterval = 6
        let (data, response) = try await send(request, to: base)
        try check(response, data)
        struct Pong: Decodable { let ok: Bool; let name: String? }
        return (try? JSONDecoder().decode(Pong.self, from: data))?.name ?? base.host() ?? "Mac"
    }

    /// Zip what `content` needs and upload it. `progress` gets 0...1 while the zip is sent.
    /// Returns the bench page for the result.
    static func send(
        _ capture: Capture, _ content: Content, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        guard let base = baseURL() else { throw Failure(errorDescription: "Set the Mac's address first (⋯ → Mac address).") }

        let zip = try await Task.detached { try makeZip(capture, content) }.value
        defer { try? FileManager.default.removeItem(at: zip) }

        var components = URLComponents(url: base.appendingPathComponent("api/uploads"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "id", value: capture.id),
            URLQueryItem(name: "kind", value: content.rawValue),
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = content == .photos ? 600 : 120

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.upload(
                for: request, fromFile: zip, delegate: UploadProgress(onProgress: progress))
        } catch {
            throw unreachable(base, error)
        }
        try check(response, data)
        return base.appendingPathComponent("scan/output/\(capture.id)")
    }

    // MARK: - Helpers

    private static func makeZip(_ capture: Capture, _ content: Content) throws -> URL {
        switch content {
        case .photos:
            // A scan's folder is just Images/ + capture.json, which is what the Mac wants.
            return try CaptureStore.zip(folder: capture.folder, name: "\(capture.id)-photos")
        case .model:
            return try makeModelZip(capture)
        }
    }

    /// Only the model and the device report, not the photos.
    private static func makeModelZip(_ capture: Capture) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("MacUpload-\(UUID().uuidString)", isDirectory: true)
        let folder = staging.appendingPathComponent(capture.id, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: capture.modelURL, to: folder.appendingPathComponent("model.usdz"))
        if fm.fileExists(atPath: capture.metadataURL.path) {
            try fm.copyItem(at: capture.metadataURL, to: folder.appendingPathComponent("capture.json"))
        }
        return try CaptureStore.zip(folder: folder, name: "\(capture.id)-model")
    }

    private static func send(_ request: URLRequest, to base: URL) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch {
            throw unreachable(base, error)
        }
    }

    private static func unreachable(_ base: URL, _ error: Error) -> Failure {
        Failure(errorDescription: """
            Couldn't reach the Mac at \(base.host() ?? base.absoluteString). Check that `npm run dev` is running in web/, \
            the iPhone is on the same Wi-Fi, and Local Network access is allowed for ScanForge in Settings. \
            (\(error.localizedDescription))
            """)
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Double) -> Void

        init(onProgress: @escaping @Sendable (Double) -> Void) {
            self.onProgress = onProgress
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        }
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            struct Problem: Decodable { let error: String }
            let message = (try? JSONDecoder().decode(Problem.self, from: data))?.error ?? "HTTP \(http.statusCode)"
            throw Failure(errorDescription: "The Mac refused the upload: \(message)")
        }
    }
}
