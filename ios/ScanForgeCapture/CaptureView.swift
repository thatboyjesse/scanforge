import RealityKit
import SwiftUI
import UIKit

/// Guided Object Capture: Apple's ObjectCaptureView shows the camera, the bounding box and the
/// coverage dial; we add the buttons for each step. Photos are saved with LiDAR depth and gravity,
/// which video frames lack, so reconstruction gets real-world scale and an upright model.
struct CaptureView: View {
    let onDone: (Capture?) -> Void

    @Environment(CaptureStore.self) private var store
    // Created in start(), not as `@State var session = ObjectCaptureSession()`: SwiftUI runs that
    // initial value every time the view struct is rebuilt, making throwaway sessions while the real
    // one is running. Only one ObjectCaptureSession may exist at a time.
    @State private var session: ObjectCaptureSession?
    @State private var capture: Capture?
    @State private var passes = 1
    @State private var overCapture = CaptureMetadata.overCaptureEnabled
    /// Which loop the user is on, and which they've done. Apple's ring only tracks going around at
    /// whatever height the phone is held, so the app has to ask for the top and the underside.
    @State private var pass = PassKind.around
    @State private var donePasses: [PassKind] = []
    @State private var closeUps = 0
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            if let session {
                if session.state != .completed {
                    ObjectCaptureView(session: session)
                        .ignoresSafeArea()
                }
                // Text goes at the top and only buttons at the bottom, so nothing covers the object and
                // Apple's coverage ring around it.
                VStack(spacing: 8) {
                    topBar(session)
                    instructions(session)
                    feedbackBanner(session)
                    Spacer()
                    controls(session)
                }
                .padding()
            } else {
                ProgressView("Starting camera…")
            }
        }
        .task { start() }
        .onChange(of: session?.state) { _, state in
            if let state { handle(state) }
        }
        // Auto-lock during "Saving photos…" sends the app to the background, where iOS stops the
        // camera session and can kill the app before the photos are written.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("Capture failed", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { onDone(nil) }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Pieces

    private func topBar(_ session: ObjectCaptureSession) -> some View {
        HStack {
            Button("Cancel") {
                Diagnostics.shared.end("capture", ["result": "cancelled", "shots": "\(session.numberOfShotsTaken)"])
                session.cancel()
                if let capture { store.delete(capture) }
                onDone(nil)
            }
            .buttonStyle(.bordered)
            .disabled(session.state == .finishing)
            Spacer()
            if case .capturing = session.state {
                Text("\(session.numberOfShotsTaken) / \(session.maximumNumberOfInputImages) photos · pass \(passes)")
                    .font(.footnote.monospacedDigit())
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    /// What to do now, at the top of the screen.
    @ViewBuilder
    private func instructions(_ session: ObjectCaptureSession) -> some View {
        let text: (String, String?)? = switch session.state {
        case .ready: ("Point at the product on a plain surface.",
                      "Use soft, even light: no direct sun or hard shadows. A smooth surface works better than wrinkled cloth, which can end up in the model.")
        case .detecting: ("Adjust the box so it just fits the product.", nil)
        case .capturing where session.userCompletedScanPass: nil
        case .capturing: (pass.instruction, pass.detail)
        default: nil
        }
        if let (title, detail) = text {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        } else if case .finishing = session.state {
            ProgressView("Saving photos… keep the app open.")
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    /// Warnings from Object Capture (too dark, too fast…), under the instructions.
    @ViewBuilder
    private func feedbackBanner(_ session: ObjectCaptureSession) -> some View {
        if let message = feedbackMessage(session.feedback) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .transition(.opacity)
                .animation(.easeOut(duration: 0.2), value: message)
        }
    }

    /// Buttons only; kept small and to the sides while capturing.
    @ViewBuilder
    private func controls(_ session: ObjectCaptureSession) -> some View {
        switch session.state {
        case .initializing:
            ProgressView("Starting camera…")
        case .ready:
            Button("Continue") { _ = session.startDetecting() }
                .buttonStyle(.borderedProminent)
        case .detecting:
            HStack {
                Button("Reset box") { _ = session.resetDetection() }
                    .buttonStyle(.bordered)
                Button("Start capture") { startCapturing(session) }
                    .buttonStyle(.borderedProminent)
            }
        case .capturing where session.userCompletedScanPass:
            // The ring is full at this point, so this panel can sit over it.
            let next = PassKind.recommended(after: donePasses + [pass])
            VStack(spacing: 12) {
                Text("Pass \(passes) done.").font(.headline)
                if let next {
                    Text("Next: \(next.suggestion)").font(.callout).multilineTextAlignment(.center)
                } else {
                    Text("Top, sides and underside are covered. Finish, or add a low pass for more detail.")
                        .font(.callout).multilineTextAlignment(.center)
                }
                passButton(.above, next: next, session: session)
                passButton(.flipped, next: next, session: session)
                passButton(.below, next: next, session: session)
                Button("Finish") {
                    Diagnostics.shared.log("capture.finishTapped", ["shots": "\(session.numberOfShotsTaken)", "passes": "\(passes)"])
                    session.finish()
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        case .capturing:
            HStack {
                Spacer()
                closeUpButton(session)
            }
        default:
            EmptyView()
        }
    }

    /// Start another loop; the recommended one is the prominent button.
    @ViewBuilder
    private func passButton(_ kind: PassKind, next: PassKind?, session: ObjectCaptureSession) -> some View {
        let button = Button(kind.buttonTitle, systemImage: kind.systemImage) {
            donePasses.append(pass)
            pass = kind
            passes += 1
            Diagnostics.shared.log("capture.newPass", ["pass": "\(passes)", "kind": kind.rawValue])
            if kind == .flipped { session.beginNewScanPassAfterFlip() } else { session.beginNewScanPass() }
        }
        if kind == next {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    /// Manual shot on top of the automatic ones: close-ups put more pixels on small details, which is
    /// what makes the texture sharper.
    private func closeUpButton(_ session: ObjectCaptureSession) -> some View {
        Button {
            session.requestImageCapture()
            closeUps += 1
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "camera.macro")
                    .font(.title2)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(.white))
                    .foregroundStyle(.black)
                Text(closeUps == 0 ? "Close-up" : "Close-up · \(closeUps)")
                    .font(.caption2.weight(.semibold))
            }
        }
        .buttonStyle(.plain)
        .disabled(!session.canRequestImageCapture)
        .opacity(session.canRequestImageCapture ? 1 : 0.4)
        .accessibilityLabel("Take a close-up photo")
    }

    private func feedbackMessage(_ feedback: Set<ObjectCaptureSession.Feedback>) -> String? {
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
        guard session == nil else { return }
        guard ObjectCaptureSession.isSupported else {
            errorMessage = "This device can't run guided capture. It needs an iPhone or iPad Pro with LiDAR."
            return
        }
        do {
            let capture = try store.makeCapture()
            self.capture = capture
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = capture.checkpointDir
            // Extra photos beyond what the phone's own build needs; Mac builds (Send photos to Mac) use
            // them. A switch in the ⋯ menu; it can only be set when the session starts.
            configuration.isOverCaptureEnabled = overCapture
            let session = ObjectCaptureSession()
            session.start(imagesDirectory: capture.imagesDir, configuration: configuration)
            self.session = session
            Diagnostics.shared.begin("capture", ["id": capture.id, "overCapture": "\(overCapture)"])
        } catch {
            Diagnostics.shared.error("capture.startFailed", error)
            errorMessage = error.localizedDescription
        }
    }

    private func startCapturing(_ session: ObjectCaptureSession) {
        // Write capture.json now, marked interrupted, so a capture cut short (app killed while
        // saving) still carries the device report; completion clears the flag.
        if let capture { saveMetadata(for: capture, interrupted: true) }
        session.startCapturing()
    }

    private func handle(_ state: ObjectCaptureSession.CaptureState) {
        Diagnostics.shared.log("capture.state", [
            "state": String(describing: state),
            "shots": "\(session?.numberOfShotsTaken ?? 0)",
            "thermal": DeviceReport.thermalStateName(ProcessInfo.processInfo.thermalState),
        ])
        switch state {
        case .completed:
            guard let capture else { return onDone(nil) }
            saveMetadata(for: capture, interrupted: false)
            Diagnostics.shared.end("capture", ["result": "completed", "id": capture.id, "photos": "\(capture.imageCount)", "passes": "\(passes)"])
            store.reload()
            onDone(capture)
        case .failed(let error):
            Diagnostics.shared.error("capture.failed", error, ["photos": "\(capture?.imageCount ?? 0)"])
            Diagnostics.shared.end("capture", ["result": "failed"], level: .error)
            // Keep photos that were already written; only throw away a capture with none.
            if let capture {
                if capture.imageCount == 0 { store.delete(capture) } else { store.reload() }
            }
            errorMessage = error.localizedDescription
        default:
            break
        }
    }

    private func saveMetadata(for capture: Capture, interrupted: Bool) {
        let metadata = CaptureMetadata(
            createdAt: Date(), app: CaptureMetadata.appVersion, device: .current(),
            shots: capture.imageCount, passes: passes, onDevice: nil,
            interrupted: interrupted ? true : nil, overCapture: overCapture)
        do {
            try store.save(metadata, for: capture)
        } catch {
            Diagnostics.shared.error("capture.saveMetadataFailed", error, ["id": capture.id])
        }
    }
}

/// The loops of a capture, in the order the app suggests them: around at product height, from above
/// (the top), flipped (the underside); a low loop adds detail near the base.
enum PassKind: String {
    case around, above, flipped, below

    static func recommended(after done: [PassKind]) -> PassKind? {
        [.above, .flipped].first { !done.contains($0) }
    }

    var instruction: String {
        switch self {
        case .around: "Walk slowly around the product at its height until the ring fills."
        case .above: "Now from above: raise the phone, tilt it down at the top and walk around again."
        case .flipped: "Underside: walk around the flipped product until the ring fills."
        case .below: "Low pass: hold the phone just above the surface and walk around."
        }
    }

    var detail: String {
        switch self {
        case .around: "Move in close to logos, labels and stitching and tap Close-up for sharper detail."
        case .above: "Keep the whole top in view, about 45° down. Tap Close-up over any details on top."
        case .flipped: "Turn it over gently and keep it in the same spot. Skip this if it can't be flipped."
        case .below: "Good for shoes and anything with detail near the bottom edge."
        }
    }

    var suggestion: String {
        switch self {
        case .above: "scan the top from above."
        case .flipped: "flip it to scan the underside."
        case .below: "a low pass near the surface."
        case .around: "walk around again."
        }
    }

    var buttonTitle: String {
        switch self {
        case .above: "Scan the top (from above)"
        case .flipped: "Flip and scan the underside"
        case .below: "Scan from a lower angle"
        case .around: "Walk around again"
        }
    }

    var systemImage: String {
        switch self {
        case .above: "arrow.down.to.line"
        case .flipped: "arrow.triangle.2.circlepath"
        case .below: "arrow.up.to.line"
        case .around: "arrow.clockwise"
        }
    }
}
