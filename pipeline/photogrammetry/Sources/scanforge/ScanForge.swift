import ArgumentParser
import Foundation
import RealityKit

/// Reconstructs a textured 3D model from a folder of photos using Apple Object Capture
/// (RealityKit `PhotogrammetrySession`). With `--json`, progress and results are written
/// to stdout as one JSON object per line so the Node worker can follow along.
@main
struct ScanForge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scanforge",
        abstract: "Reconstruct a 3D model from photos using Apple Object Capture."
    )

    @Argument(help: "Folder of input images (HEIC, JPG or PNG).")
    var input: String

    @Argument(help: "Output .usdz file, or a folder to get OBJ + USDA + texture files.")
    var output: String

    @Option(name: .shortAndLong, help: "Detail level: preview | reduced | medium | full | raw.")
    var detail: Detail = .medium

    @Option(name: .shortAndLong, help: "Image ordering: unordered | sequential (use sequential for turntable shots taken in order).")
    var ordering: Ordering = .unordered

    @Option(name: .shortAndLong, help: "Feature sensitivity: normal | high (high helps low-texture objects, slower).")
    var sensitivity: Sensitivity = .normal

    @Flag(help: "Disable automatic object masking (keep the background).")
    var noMasking = false

    @Flag(help: "Emit JSON lines on stdout instead of human-readable progress.")
    var json = false

    func run() async throws {
        let log = Emitter(json: json)

        guard PhotogrammetrySession.isSupported else {
            log.error("Object Capture is not supported on this Mac (needs Apple Silicon, or an Intel Mac with a 4 GB+ AMD GPU).")
            throw ExitCode(2)
        }

        let inputURL = URL(fileURLWithPath: input, isDirectory: true)
        let outputURL = URL(fileURLWithPath: output)
        let imageCount = countImages(in: inputURL)
        guard imageCount > 0 else {
            log.error("No images found in \(inputURL.path).")
            throw ExitCode(3)
        }

        if outputURL.pathExtension.lowercased() != "usdz" {
            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
        } else {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        var config = PhotogrammetrySession.Configuration()
        config.sampleOrdering = ordering.value
        config.featureSensitivity = sensitivity.value
        config.isObjectMaskingEnabled = !noMasking

        let session = try PhotogrammetrySession(input: inputURL, configuration: config)
        let started = Date()
        var invalid = 0
        var skipped = 0
        var failed = false

        log.event("start", ["input": inputURL.path, "output": outputURL.path,
                            "images": imageCount, "detail": detail.rawValue])

        try session.process(requests: [.modelFile(url: outputURL, detail: detail.value)])

        // The outputs stream stays open after processing ends (the session can take more
        // requests), so leave the loop explicitly or the CLI never exits.
        outputs: for try await message in session.outputs {
            switch message {
            case .requestProgress(_, let fraction):
                log.progress(fraction)
            case .invalidSample(let id, let reason):
                invalid += 1
                log.event("invalidSample", ["id": id, "reason": reason])
            case .skippedSample(let id):
                skipped += 1
                log.event("skippedSample", ["id": id])
            case .automaticDownsampling:
                log.event("automaticDownsampling", [:])
            case .requestError(_, let error):
                failed = true
                log.error("Reconstruction failed: \(error.localizedDescription)")
            case .requestComplete(_, let result):
                if case .modelFile(let url) = result {
                    log.event("modelReady", ["path": url.path])
                }
            case .processingCancelled:
                failed = true
                log.error("Processing was cancelled.")
                break outputs
            case .processingComplete:
                log.event("complete", [
                    "output": outputURL.path,
                    "seconds": Int(Date().timeIntervalSince(started)),
                    "images": imageCount,
                    "invalidSamples": invalid,
                    "skippedSamples": skipped,
                    "ok": !failed,
                ])
                break outputs
            default:
                break // inputComplete, stitchingIncomplete, progress info, future cases
            }
        }

        if failed { throw ExitCode(1) }
    }

    private func countImages(in folder: URL) -> Int {
        let exts: Set<String> = ["heic", "heif", "jpg", "jpeg", "png", "tif", "tiff"]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { exts.contains(($0 as NSString).pathExtension.lowercased()) }.count
    }
}

// MARK: - Options

enum Detail: String, ExpressibleByArgument, CaseIterable {
    case preview, reduced, medium, full, raw

    var value: PhotogrammetrySession.Request.Detail {
        switch self {
        case .preview: return .preview
        case .reduced: return .reduced
        case .medium: return .medium
        case .full: return .full
        case .raw: return .raw
        }
    }
}

enum Ordering: String, ExpressibleByArgument, CaseIterable {
    case unordered, sequential

    var value: PhotogrammetrySession.Configuration.SampleOrdering {
        self == .sequential ? .sequential : .unordered
    }
}

enum Sensitivity: String, ExpressibleByArgument, CaseIterable {
    case normal, high

    var value: PhotogrammetrySession.Configuration.FeatureSensitivity {
        self == .high ? .high : .normal
    }
}

// MARK: - Output

struct Emitter {
    let json: Bool

    func event(_ name: String, _ fields: [String: Any]) {
        if json {
            var payload = fields
            payload["event"] = name
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) {
                print(line)
                fflush(stdout)
            }
        } else {
            let details = fields.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
            FileHandle.standardError.write("[\(name)] \(details)\n".data(using: .utf8)!)
        }
    }

    func progress(_ fraction: Double) {
        event("progress", ["fraction": (fraction * 1000).rounded() / 1000])
    }

    func error(_ message: String) {
        event("error", ["message": message])
    }
}
