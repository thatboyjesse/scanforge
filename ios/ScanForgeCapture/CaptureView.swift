import RealityKit
import SwiftUI

/// Guided Object Capture: Apple's ObjectCaptureView shows the camera, the bounding box and the
/// coverage dial; we add the buttons for each step. Photos are saved with LiDAR depth and gravity,
/// which video frames lack, so reconstruction gets real-world scale and an upright model.
struct CaptureView: View {
    let onDone: (Capture?) -> Void

    @Environment(CaptureStore.self) private var store
    @State private var session = ObjectCaptureSession()
    @State private var capture: Capture?
    @State private var passes = 1
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            if session.state != .completed {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            }
            VStack {
                topBar
                Spacer()
                feedbackBanner
                controls
            }
            .padding()
        }
        .task { start() }
        .onChange(of: session.state) { _, state in handle(state) }
        .alert("Capture failed", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { onDone(nil) }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Pieces

    private var topBar: some View {
        HStack {
            Button("Cancel") {
                session.cancel()
                if let capture { store.delete(capture) }
                onDone(nil)
            }
            .buttonStyle(.bordered)
            Spacer()
            if case .capturing = session.state {
                Text("\(session.numberOfShotsTaken) / \(session.maximumNumberOfInputImages) photos · pass \(passes)")
                    .font(.footnote.monospacedDigit())
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    @ViewBuilder
    private var feedbackBanner: some View {
        if let message = feedbackMessage {
            Text(message)
                .font(.callout)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch session.state {
        case .initializing:
            ProgressView("Starting camera…")
        case .ready:
            step("Point at the product on a plain surface.", button: "Continue") {
                _ = session.startDetecting()
            }
        case .detecting:
            VStack(spacing: 12) {
                Text("Adjust the box so it just fits the product.").font(.callout)
                HStack {
                    Button("Reset box") { _ = session.resetDetection() }
                        .buttonStyle(.bordered)
                    Button("Start capture") { session.startCapturing() }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .capturing where session.userCompletedScanPass:
            VStack(spacing: 12) {
                Text("Pass \(passes) done.").font(.headline)
                Button("Flip the product and scan the underside") {
                    passes += 1
                    session.beginNewScanPassAfterFlip()
                }
                .buttonStyle(.borderedProminent)
                Button("Scan again from a lower angle") {
                    passes += 1
                    session.beginNewScanPass()
                }
                .buttonStyle(.bordered)
                Button("Finish") { session.finish() }
                    .buttonStyle(.bordered)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        case .capturing:
            Text("Walk slowly around the product until the ring fills.")
                .font(.callout)
        case .finishing:
            ProgressView("Saving photos…")
        default:
            EmptyView()
        }
    }

    private func step(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Text(text).font(.callout).multilineTextAlignment(.center)
            Button(button, action: action).buttonStyle(.borderedProminent)
        }
    }

    private var feedbackMessage: String? {
        let feedback = session.feedback
        if feedback.contains(.environmentTooDark) { return "Too dark: add more light." }
        if feedback.contains(.environmentLowLight) { return "Low light: move somewhere brighter." }
        if feedback.contains(.movingTooFast) { return "Slow down." }
        if feedback.contains(.objectTooClose) { return "Move back a little." }
        if feedback.contains(.objectTooFar) { return "Move closer." }
        if feedback.contains(.outOfFieldOfView) { return "Keep the product in view." }
        if feedback.contains(.objectNotFlippable) { return "This product shouldn't be flipped: scan again from a lower angle instead." }
        return nil
    }

    // MARK: - Session

    private func start() {
        guard ObjectCaptureSession.isSupported else {
            errorMessage = "This device can't run guided capture. It needs an iPhone or iPad Pro with LiDAR."
            return
        }
        do {
            let capture = try store.makeCapture()
            self.capture = capture
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = capture.checkpointDir
            session.start(imagesDirectory: capture.imagesDir, configuration: configuration)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handle(_ state: ObjectCaptureSession.CaptureState) {
        switch state {
        case .completed:
            guard let capture else { return onDone(nil) }
            let metadata = CaptureMetadata(
                createdAt: Date(), app: appVersion, device: .current(),
                shots: capture.imageCount, passes: passes, onDevice: nil)
            try? store.save(metadata, for: capture)
            store.reload()
            onDone(capture)
        case .failed(let error):
            if let capture { store.delete(capture) }
            errorMessage = error.localizedDescription
        default:
            break
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        return "ScanForgeCapture \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}
