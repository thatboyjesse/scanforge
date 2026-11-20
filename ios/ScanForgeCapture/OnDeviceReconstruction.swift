import Foundation
import RealityKit

/// Builds model.usdz on the phone (the self-serve "device" route in routing.js).
/// iOS only supports reduced detail; the session checkpoint from capture makes it faster.
enum OnDeviceReconstruction {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func build(
        _ capture: Capture, settings: BuildSettings = .standard, progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        var configuration = PhotogrammetrySession.Configuration(checkpointDirectory: capture.checkpointDir)
        configuration.featureSensitivity = settings.hardProduct ? .high : .normal
        configuration.sampleOrdering = settings.photosInOrder ? .sequential : .unordered
        configuration.isObjectMaskingEnabled = settings.removeBackground
        let session = try PhotogrammetrySession(input: capture.imagesDir, configuration: configuration)
        try session.process(requests: [.modelFile(url: capture.modelURL)])

        // The outputs stream stays open after processing ends, so leave the loop explicitly
        // (same as scanforge on the Mac).
        outputs: for try await output in session.outputs {
            switch output {
            case .requestProgress(_, let fraction):
                await progress(fraction)
            case .requestError(_, let error):
                throw error
            case .processingCancelled:
                throw Failure(errorDescription: "Reconstruction was cancelled.")
            case .processingComplete:
                break outputs
            default:
                break
            }
        }

        guard FileManager.default.fileExists(atPath: capture.modelURL.path) else {
            throw Failure(errorDescription: "Reconstruction finished without a model.")
        }

        if settings.sharpness > 0 {
            let url = capture.modelURL, amount = settings.sharpness
            _ = try await Task.detached(priority: .userInitiated) { try TextureSharpener.sharpen(usdz: url, amount: amount) }.value
        }
    }
}
