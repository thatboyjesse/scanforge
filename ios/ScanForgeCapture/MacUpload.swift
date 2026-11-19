import Foundation

/// TEMPORARY: send a built model to the Mac over Wi-Fi, until real uploads (Supabase storage +
/// queue) exist. The Mac side is the web/ test bench (`npm run dev` in web/): POST /api/uploads
/// takes a zip of model.usdz + capture.json, runs the pipeline on it, and the result shows up at
/// http://<mac>:3000. The address is typed once in the app (the bench home page shows it).
enum MacUpload {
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

    /// Zip model.usdz + capture.json and upload them. Returns the bench page for the result.
    static func send(_ capture: Capture) async throws -> URL {
        guard let base = baseURL() else { throw Failure(errorDescription: "Set the Mac's address first (⋯ → Mac address).") }

        let zip = try await Task.detached { try makeZip(capture) }.value
        defer { try? FileManager.default.removeItem(at: zip) }

        var components = URLComponents(url: base.appendingPathComponent("api/uploads"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "id", value: capture.id)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: zip)
        } catch {
            throw unreachable(base, error)
        }
        try check(response, data)
        return base.appendingPathComponent("scan/output/\(capture.id)")
    }

    // MARK: - Helpers

    /// Only what the Mac needs: the model and the device report, not the photos.
    private static func makeZip(_ capture: Capture) throws -> URL {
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

    private static func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            struct Problem: Decodable { let error: String }
            let message = (try? JSONDecoder().decode(Problem.self, from: data))?.error ?? "HTTP \(http.statusCode)"
            throw Failure(errorDescription: "The Mac refused the upload: \(message)")
        }
    }
}
