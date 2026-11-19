import QuickLook
import SwiftUI
import UIKit

struct CaptureListView: View {
    @Environment(CaptureStore.self) private var store
    @State private var capturing = false

    var body: some View {
        NavigationStack {
            List {
                if store.captures.isEmpty {
                    ContentUnavailableView(
                        "No captures yet",
                        systemImage: "cube.transparent",
                        description: Text("Put the product on a plain, matte surface with even light, then tap New capture."))
                }
                ForEach(store.captures) { capture in
                    CaptureRow(capture: capture)
                }
                .onDelete { offsets in
                    offsets.map { store.captures[$0] }.forEach(store.delete)
                }
            }
            .navigationTitle("Captures")
            .toolbar {
                Button("New capture", systemImage: "camera.viewfinder") { capturing = true }
            }
            .fullScreenCover(isPresented: $capturing) {
                CaptureView { _ in capturing = false }
            }
            .refreshable { store.reload() }
        }
    }
}

private struct CaptureRow: View {
    let capture: Capture

    @Environment(CaptureStore.self) private var store
    @State private var buildProgress: Double?
    @State private var shareURL: URL?
    @State private var previewURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(capture.id).font(.headline)
            Text(summary).font(.caption).foregroundStyle(.secondary)

            if let buildProgress {
                ProgressView("Building on iPhone…", value: buildProgress)
            }

            HStack {
                Button("Share", systemImage: "square.and.arrow.up") { share() }
                Spacer()
                if capture.hasModel {
                    Button("View", systemImage: "arkit") { previewURL = capture.modelURL }
                } else {
                    Button("Build on iPhone", systemImage: "cube") { build() }
                        .disabled(buildProgress != nil)
                }
            }
            .buttonStyle(.bordered)
            .font(.callout)
        }
        .padding(.vertical, 4)
        .quickLookPreview($previewURL)
        .sheet(item: $shareURL) { url in
            ShareSheet(items: [url])
        }
        .alert("Something went wrong", isPresented: .constant(errorMessage != nil)) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var summary: String {
        var parts = ["\(capture.imageCount) photos"]
        let metadata = store.metadata(for: capture)
        if metadata == nil || metadata?.interrupted == true {
            parts.append("interrupted while saving")
        }
        if let metadata {
            parts.append("\(metadata.passes) pass\(metadata.passes == 1 ? "" : "es")")
            if let onDevice = metadata.onDevice {
                parts.append("built on iPhone in \(onDevice.seconds)s, \(onDevice.bytes / 1_000_000) MB")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func share() {
        let store = store, capture = capture
        Task {
            do {
                // Zipping hundreds of photos takes a few seconds; keep it off the main thread.
                shareURL = try await Task.detached { try store.zip(capture) }.value
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func build() {
        buildProgress = 0
        let started = Date()
        Task {
            do {
                try await OnDeviceReconstruction.build(capture) { buildProgress = $0 }
                if var metadata = store.metadata(for: capture) {
                    let bytes = (try? FileManager.default.attributesOfItem(atPath: capture.modelURL.path)[.size] as? Int) ?? 0
                    metadata.onDevice = .init(seconds: Int(Date().timeIntervalSince(started)), bytes: bytes)
                    try? store.save(metadata, for: capture)
                }
                store.reload()
            } catch {
                errorMessage = error.localizedDescription
            }
            buildProgress = nil
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
