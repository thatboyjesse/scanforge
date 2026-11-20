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
        /// Why it failed, e.g. "Reconstruction failed: … error 6."
        let error: String?
    }

    /// Settings for building photos on the Mac (web/lib/uploads.js).
    enum Detail: String, CaseIterable, Identifiable {
        case preview, reduced, medium, full, raw
        var id: String { rawValue }
        var title: String {
            switch self {
            case .preview: "Preview"
            case .reduced: "Reduced"
            case .medium: "Medium"
            case .full: "Full"
            case .raw: "Raw"
            }
        }
        var explanation: String {
            switch self {
            case .preview: "Fastest, rough shape. Good for checking a capture."
            case .reduced: "Like an iPhone build, made on the Mac."
            case .medium: "The default: good detail, small web file."
            case .full: "Sharper shape and textures, slower and bigger."
            case .raw: "Everything Apple can make. Very large; for editing."
            }
        }
    }

    /// Run a photo upload's Mac build again with other settings.
    static func retry(_ capture: Capture, detail: Detail, hardProduct: Bool) async throws {
        guard let base = baseURL() else { throw Failure(errorDescription: "Set the Mac's address first (⋯ → Mac address).") }
        var request = URLRequest(url: base.appendingPathComponent("api/uploads/\(capture.id)/retry"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["detail": detail.rawValue, "sensitivity": hardProduct ? "high" : "normal"])
        request.timeoutInterval = 15
        let (data, response) = try await send(request, to: base)
        try check(response, data)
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

    /// Finished-product downloads from the Mac (web/lib/downloads.js), named after the product.
    enum DownloadFormat: String, CaseIterable, Identifiable {
        case zip, full, glb, usdz
        var id: String { rawValue }
        var title: String {
            switch self {
            case .zip: "Everything (.zip)"
            case .full: "For Blender (.glb)"
            case .glb: "Web model (.glb)"
            case .usdz: "Apple USDZ (.usdz)"
            }
        }
        var systemImage: String {
            switch self {
            case .zip: "doc.zipper"
            case .full: "cube"
            case .glb: "globe"
            case .usdz: "arkit"
            }
        }
    }

    /// Download a finished product from the Mac into a temp folder; returns the file (named by the
    /// Mac, e.g. "Dunks (Blender).glb"). `progress` gets 0...1 once bytes start arriving.
    static func download(
        _ capture: Capture, _ format: DownloadFormat, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        guard let base = baseURL() else { throw Failure(errorDescription: "Set the Mac's address first (⋯ → Mac address).") }
        var components = URLComponents(
            url: base.appendingPathComponent("api/scans/output/\(capture.id)/download"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 600 // the Mac builds the zip / Blender copy before sending

        let (downloaded, response): (URL, URLResponse)
        do {
            (downloaded, response) = try await URLSession.shared.download(
                for: request, delegate: DownloadProgress(onProgress: progress))
        } catch {
            throw unreachable(base, error)
        }
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw Failure(errorDescription: "This model isn't on the Mac yet. Send it to the Mac first.")
        }
        try check(response, (try? Data(contentsOf: downloaded)) ?? Data())

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(response.suggestedFilename ?? "\(capture.id).\(format == .full ? "glb" : format.rawValue)")
        try FileManager.default.moveItem(at: downloaded, to: file)
        return file
    }

    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let onProgress: @Sendable (Double) -> Void

        init(onProgress: @escaping @Sendable (Double) -> Void) {
            self.onProgress = onProgress
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        // Required by the protocol; the async download(for:) call hands back the file itself.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }

    /// Save the lit product shot as the Mac's thumbnail (keeps the Mac's saved camera angle).
    static func setThumbnail(_ png: Data, for capture: Capture) async throws {
        guard let base = baseURL() else { return }
        var request = URLRequest(url: base.appendingPathComponent("api/scans/output/\(capture.id)/thumbnail"))
        request.httpMethod = "PUT"
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.upload(for: request, from: png)
        } catch {
            throw unreachable(base, error)
        }
        try check(response, data)
    }

    /// Bring a thumbnail made on the bench down to the phone, if the Mac's is newer than ours.
    /// Quiet: returns false on any problem (Mac off, other Wi-Fi, no thumbnail).
    static func syncThumbnail(for capture: Capture) async -> Bool {
        guard let base = baseURL() else { return false }
        let folder = base.appendingPathComponent("files/output/\(capture.id)")
        var request = URLRequest(url: folder.appendingPathComponent("manifest.json"))
        request.timeoutInterval = 4
        struct Manifest: Decodable { let thumbnail: String?; let updatedAt: String? }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              let name = manifest.thumbnail
        else { return false }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let remoteDate = manifest.updatedAt.flatMap { formatter.date(from: $0) } ?? .distantFuture
        let localDate = (try? capture.thumbnailURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
        guard remoteDate > localDate else { return false }

        var imageRequest = URLRequest(url: folder.appendingPathComponent(name))
        imageRequest.timeoutInterval = 15
        guard let (png, imageResponse) = try? await URLSession.shared.data(for: imageRequest),
              (imageResponse as? HTTPURLResponse)?.statusCode == 200,
              png.starts(with: [0x89, 0x50, 0x4E, 0x47])
        else { return false }
        return (try? png.write(to: capture.thumbnailURL, options: .atomic)) != nil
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
