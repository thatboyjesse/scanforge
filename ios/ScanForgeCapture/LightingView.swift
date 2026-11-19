import SwiftUI
import WebKit

/// Choose how shoppers see the product in the web viewer. The preview is the real viewer page,
/// served by the Mac (it needs the Mac's GLB), so it only works once the model is on the Mac;
/// lighting chosen before that is kept in capture.json and applied when the Mac finishes it.
struct LightingView: View {
    let capture: Capture

    @Environment(CaptureStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var lighting = Lighting.standard
    @State private var saved = Lighting.standard
    @State private var preview: Preview = .checking
    @State private var modelLoaded = false
    @State private var saving = false
    @State private var errorMessage: String?
    @State private var bridge = ViewerBridge()

    private enum Preview: Equatable {
        case checking
        case ready(URL)
        case notOnMac
        case unreachable(String)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewArea
                    .frame(maxWidth: .infinity)
                    .frame(height: 300)
                    .background(Color(.secondarySystemBackground))
                controls
            }
            .navigationTitle("Lighting")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { save() }
                        .disabled(saving || lighting == saved)
                }
            }
            .alert("Couldn't save", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .task { await load() }
        }
    }

    // MARK: - Preview

    @ViewBuilder
    private var previewArea: some View {
        switch preview {
        case .checking:
            ProgressView("Connecting to the Mac…")
        case .ready(let url):
            ZStack {
                ViewerWebView(url: url, lighting: lighting, bridge: bridge, onModelLoaded: { modelLoaded = true })
                if !modelLoaded {
                    ProgressView("Loading the web viewer…")
                        .padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        case .notOnMac:
            ContentUnavailableView(
                "Not on the Mac yet",
                systemImage: "desktopcomputer",
                description: Text("The live preview uses the Mac's web version. You can still choose lighting now; it's applied when you send the model."))
        case .unreachable(let message):
            ContentUnavailableView(
                "No preview",
                systemImage: "wifi.exclamationmark",
                description: Text(message))
        }
    }

    // MARK: - Controls

    private var controls: some View {
        Form {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Lighting.presets, id: \.name) { preset in
                            let selected = preset.lighting == lighting
                            Button(preset.name) { lighting = preset.lighting }
                                .buttonStyle(.bordered)
                                .tint(selected ? .accentColor : .secondary)
                                .fontWeight(selected ? .semibold : .regular)
                        }
                    }
                }
            } header: {
                Text("Presets")
            } footer: {
                Text(lighting == saved ? "This is what shoppers see." : "Not saved yet: only you see this.")
            }

            Section("Adjust") {
                slider("Brightness", value: $lighting.exposure, in: 0.3...2.5)
                slider("Shadow strength", value: $lighting.shadowIntensity, in: 0...1)
                slider("Shadow softness", value: $lighting.shadowSoftness, in: 0...1)
                Picker("Environment", selection: $lighting.environment) {
                    Text("Soft studio").tag("neutral")
                    Text("Bright room").tag("legacy")
                }
                Picker("Colour", selection: $lighting.toneMapping) {
                    Text("True colour").tag("neutral")
                    Text("Soft highlights").tag("agx")
                    Text("Punchy contrast").tag("aces")
                }
            }

            Section {
                Button("Undo changes") { lighting = saved }
                    .disabled(lighting == saved)
            } footer: {
                Text("AR (View in your room) uses your real room's light, so this only changes the 3D view on the product page.")
            }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 * 100).rounded() / 100 }),
                   in: range, step: 0.05)
        }
    }

    // MARK: - Load and save

    private func load() async {
        let current = store.metadata(for: capture)?.lighting ?? .standard
        lighting = current
        saved = current
        guard let url = MacUpload.viewerURL(for: capture) else {
            preview = .unreachable("Set the Mac's address (⋯ → Mac address) to preview the web viewer.")
            return
        }
        do {
            preview = try await MacUpload.isOnMac(capture) ? .ready(url) : .notOnMac
        } catch {
            preview = .unreachable(error.localizedDescription)
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try store.setLighting(lighting, for: capture)
                // Already on the Mac: update the shopper-facing manifest, then re-shoot the thumbnail
                // in the new lighting for the app's cards and the bench.
                if case .ready = preview {
                    try await MacUpload.setLighting(lighting, for: capture)
                    if modelLoaded, let png = try? await bridge.snapshot() {
                        try? png.write(to: capture.thumbnailURL, options: .atomic)
                        try await MacUpload.setThumbnail(png, for: capture)
                        store.reload()
                    }
                }
                saved = lighting
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            saving = false
        }
    }
}

/// Lets the Lighting screen ask the web viewer for a product shot (window.scanforgeSnapshot).
@MainActor
final class ViewerBridge {
    weak var webView: WKWebView?

    func snapshot() async throws -> Data? {
        guard let webView else { return nil }
        let result = try await webView.callAsyncJavaScript(
            "return (await window.scanforgeSnapshot()).dataUrl", contentWorld: .page)
        guard let dataURL = result as? String, let comma = dataURL.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    }
}

/// The real web viewer in a WKWebView; lighting edits are pushed in with the same hook the bench uses
/// (window.scanforgeApplyLighting in viewer.js).
private struct ViewerWebView: UIViewRepresentable {
    let url: URL
    let lighting: Lighting
    let bridge: ViewerBridge
    let onModelLoaded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onModelLoaded: onModelLoaded) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "scanforge")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        context.coordinator.lighting = lighting
        bridge.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lighting != lighting else { return }
        context.coordinator.lighting = lighting
        context.coordinator.apply(to: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "scanforge")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var lighting = Lighting.standard
        private var pageReady = false
        private let onModelLoaded: () -> Void

        init(onModelLoaded: @escaping () -> Void) { self.onModelLoaded = onModelLoaded }

        func apply(to webView: WKWebView) {
            guard pageReady else { return }
            webView.evaluateJavaScript("window.scanforgeApplyLighting && window.scanforgeApplyLighting(\(lighting.json))")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageReady = true
            // viewer.js applies the saved lighting before the model loads, so wait for the model,
            // then put the current edits back on top (in the message handler).
            webView.evaluateJavaScript("""
                (() => {
                  const v = document.getElementById('viewer');
                  const done = () => window.webkit.messageHandlers.scanforge.postMessage('loaded');
                  if (v && v.loaded) done(); else if (v) v.addEventListener('load', done, { once: true });
                })();
                """)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.body as? String == "loaded" else { return }
            if let webView = message.webView { apply(to: webView) }
            onModelLoaded()
        }
    }
}
