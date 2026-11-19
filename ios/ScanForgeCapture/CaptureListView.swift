import QuickLook
import SwiftUI
import UIKit

/// Home screen: built models as a grid of previews, then scans (photos not built yet) as a list.
struct CaptureListView: View {
    @Environment(CaptureStore.self) private var store
    @State private var capturing = false
    @State private var building: [Capture.ID: Double] = [:]
    @State private var shareURL: URL?
    @State private var previewURL: URL?
    @State private var pendingDelete: DeleteRequest?
    @State private var errorMessage: String?
    @State private var interrupted = Diagnostics.shared.interruptedActivity
    /// Upload progress (0...1) per capture while it is being sent to the Mac.
    @State private var sending: [Capture.ID: Double] = [:]
    @State private var showingMacSettings = false
    @State private var notice: Notice?
    @State private var renaming: Capture?
    @State private var newName = ""

    private var models: [Capture] { store.captures.filter(\.hasModel) }
    private var scans: [Capture] { store.captures.filter { !$0.hasModel } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if store.captures.isEmpty {
                    ContentUnavailableView(
                        "No captures yet",
                        systemImage: "cube.transparent",
                        description: Text("Put the product on a plain, matte surface with even light, then tap New capture."))
                        .padding(.top, 120)
                }
                if let interrupted {
                    interruptedBanner(interrupted)
                        .padding([.horizontal, .top])
                }
                if !store.captures.isEmpty {
                    VStack(alignment: .leading, spacing: 28) {
                        if !models.isEmpty { modelsSection }
                        if !scans.isEmpty { scansSection }
                    }
                    .padding()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("ScanForge")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Mac address…", systemImage: "desktopcomputer") { showingMacSettings = true }
                        Button("Share diagnostics", systemImage: "stethoscope") { shareDiagnostics() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New capture", systemImage: "camera.viewfinder") { capturing = true }
                }
            }
            .refreshable { store.reload() }
            .fullScreenCover(isPresented: $capturing) {
                CaptureView { _ in capturing = false }
            }
            .quickLookPreview($previewURL)
            .sheet(item: $shareURL) { url in
                ShareSheet(items: [url])
            }
            .confirmationDialog(
                pendingDelete?.title ?? "",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { request in
                Button(request.buttonLabel, role: .destructive) { delete(request) }
            } message: { request in
                Text(request.message)
            }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { capture in
                TextField("Product name", text: $newName)
                    .textInputAutocapitalization(.words)
                Button("Save") { rename(capture, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: { capture in
                Text("Shown in the app and as the product name on the web viewer. Captured \(capture.title).")
            }
            .sheet(isPresented: $showingMacSettings) {
                MacSettingsView()
            }
            // The bench's QR code, scanned with the Camera app: save the address and show it being tested.
            .onOpenURL { url in
                guard let address = MacUpload.address(fromQR: url.absoluteString) else { return }
                Diagnostics.shared.log("macAddressFromLink", ["address": address])
                MacUpload.address = address
                showingMacSettings = true
            }
            .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }), presenting: notice) { notice in
                if let link = notice.link {
                    Link("Open on this iPhone", destination: link)
                }
                Button("OK", role: .cancel) {}
            } message: { notice in
                Text(notice.message)
            }
            .alert("Something went wrong", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - Sections

    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Models", count: models.count, detail: "Tap to view in 3D and AR")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                ForEach(models) { capture in
                    ModelCard(capture: capture, metadata: store.metadata(for: capture), sending: sending[capture.id] != nil)
                        .onTapGesture { previewURL = capture.modelURL }
                        .contextMenu { modelMenu(capture) }
                        .overlay(alignment: .topTrailing) {
                            Menu { modelMenu(capture) } label: { MoreButton() }
                        }
                }
            }
        }
    }

    private var scansSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Scans", count: scans.count, detail: "Photos ready to build or send to the Mac")
            VStack(spacing: 0) {
                ForEach(scans) { capture in
                    ScanRow(
                        capture: capture,
                        metadata: store.metadata(for: capture),
                        progress: building[capture.id],
                        sendProgress: sending[capture.id],
                        onBuild: { build(capture) })
                        .contextMenu { scanMenu(capture) }
                        .overlay(alignment: .topTrailing) {
                            Menu { scanMenu(capture) } label: { MoreButton() }
                                .disabled(building[capture.id] != nil || sending[capture.id] != nil)
                        }
                    if capture.id != scans.last?.id {
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func interruptedBanner(_ activity: Diagnostics.Activity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("The app closed unexpectedly", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text("It stopped during \(activity.name == "build" ? "a build on iPhone" : "a capture") on \(activity.started.formatted(date: .abbreviated, time: .shortened)). Sharing diagnostics helps find the cause.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button("Share diagnostics") { shareDiagnostics() }
                    .buttonStyle(.borderedProminent)
                Button("Dismiss") {
                    Diagnostics.shared.clearInterruptedActivity()
                    interrupted = nil
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Menus

    @ViewBuilder
    private func modelMenu(_ capture: Capture) -> some View {
        Button("View in 3D / AR", systemImage: "arkit") { previewURL = capture.modelURL }
        Button("Rename", systemImage: "pencil") { startRename(capture) }
        Button("Send model to Mac", systemImage: "desktopcomputer") { sendToMac(capture, .model) }
            .disabled(sending[capture.id] != nil)
        Button("Share capture", systemImage: "square.and.arrow.up") { share(capture) }
        Divider()
        Button("Delete model, keep photos", systemImage: "cube.transparent") {
            pendingDelete = .model(capture)
        }
        Button("Delete everything", systemImage: "trash", role: .destructive) {
            pendingDelete = .capture(capture)
        }
    }

    @ViewBuilder
    private func scanMenu(_ capture: Capture) -> some View {
        Button("Build on iPhone", systemImage: "cube") { build(capture) }
        Button("Rename", systemImage: "pencil") { startRename(capture) }
        Button("Send photos to Mac", systemImage: "desktopcomputer") { sendToMac(capture, .photos) }
            .disabled(sending[capture.id] != nil)
        Button("Share capture", systemImage: "square.and.arrow.up") { share(capture) }
        Divider()
        Button("Delete scan", systemImage: "trash", role: .destructive) {
            pendingDelete = .capture(capture)
        }
    }

    // MARK: - Actions

    private func delete(_ request: DeleteRequest) {
        switch request {
        case .model(let capture): store.deleteModel(of: capture)
        case .capture(let capture): store.delete(capture)
        }
        pendingDelete = nil
    }

    private func share(_ capture: Capture) {
        let store = store
        Task {
            do {
                // Zipping hundreds of photos takes a few seconds; keep it off the main thread.
                shareURL = try await Task.detached { try store.zip(capture) }.value
                Diagnostics.shared.log("share", ["id": capture.id])
            } catch {
                Diagnostics.shared.error("shareFailed", error, ["id": capture.id])
                errorMessage = error.localizedDescription
            }
        }
    }

    private func startRename(_ capture: Capture) {
        newName = store.metadata(for: capture)?.name ?? ""
        renaming = capture
    }

    private func rename(_ capture: Capture, to name: String) {
        do {
            try store.rename(capture, to: name)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // Already on the Mac? Rename the bench copy too (best effort; the next send carries it anyway).
        guard store.metadata(for: capture)?.sentToMac != nil else { return }
        let finalName = store.displayName(for: capture)
        Task {
            do {
                try await MacUpload.rename(capture, to: finalName)
            } catch {
                Diagnostics.shared.error("renameOnMac.failed", error, ["id": capture.id])
            }
        }
    }

    private func sendToMac(_ capture: Capture, _ content: MacUpload.Content) {
        guard MacUpload.baseURL() != nil else {
            showingMacSettings = true
            return
        }
        sending[capture.id] = 0
        // A photo upload takes a while; auto-lock would suspend it.
        UIApplication.shared.isIdleTimerDisabled = true
        Diagnostics.shared.log("sendToMac.begin", ["id": capture.id, "kind": content.rawValue, "mac": MacUpload.address])
        Task {
            do {
                let link = try await MacUpload.send(capture, content) { fraction in
                    Task { @MainActor in
                        if sending[capture.id] != nil { sending[capture.id] = fraction }
                    }
                }
                if var metadata = store.metadata(for: capture) {
                    metadata.sentToMac = Date()
                    try? store.save(metadata, for: capture)
                }
                Diagnostics.shared.log("sendToMac.end", ["id": capture.id, "kind": content.rawValue])
                notice = Notice(
                    title: content == .photos ? "Photos sent to Mac" : "Model sent to Mac",
                    message: content == .photos
                        ? "The Mac is building the model from the photos. It appears in the test bench in about 3 minutes."
                        : "The Mac is cleaning it up and making the web version. It appears in the test bench in about a minute.",
                    link: link)
                store.reload()
            } catch {
                Diagnostics.shared.error("sendToMac.failed", error, ["id": capture.id])
                errorMessage = error.localizedDescription
            }
            sending[capture.id] = nil
            if sending.isEmpty { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    private func shareDiagnostics() {
        let folder = Diagnostics.shared.folder
        Diagnostics.shared.log("shareDiagnostics")
        Task {
            do {
                let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "")
                shareURL = try await Task.detached { try CaptureStore.zip(folder: folder, name: "ScanForge-diagnostics-\(stamp)") }.value
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func build(_ capture: Capture) {
        guard building[capture.id] == nil else { return }
        building[capture.id] = 0
        let started = Date()
        Diagnostics.shared.begin("build", ["id": capture.id, "photos": "\(capture.imageCount)"])
        Task {
            do {
                try await OnDeviceReconstruction.build(capture) { building[capture.id] = $0 }
                Diagnostics.shared.end("build", [
                    "result": "completed", "id": capture.id,
                    "seconds": "\(Int(Date().timeIntervalSince(started)))", "bytes": "\(capture.modelBytes)",
                ])
                if var metadata = store.metadata(for: capture) {
                    metadata.onDevice = .init(seconds: Int(Date().timeIntervalSince(started)), bytes: capture.modelBytes)
                    try? store.save(metadata, for: capture)
                }
                store.reload()
            } catch {
                Diagnostics.shared.error("build.failed", error, ["id": capture.id, "progress": "\(building[capture.id] ?? 0)"])
                Diagnostics.shared.end("build", ["result": "failed"], level: .error)
                errorMessage = error.localizedDescription
            }
            building[capture.id] = nil
        }
    }
}

// MARK: - Delete confirmation

private enum DeleteRequest {
    case model(Capture)
    case capture(Capture)

    var title: String {
        switch self {
        case .model: "Delete this model?"
        case .capture: "Delete this capture?"
        }
    }

    var message: String {
        switch self {
        case .model: "The photos are kept, so you can build it again or send them to the Mac."
        case .capture: "The photos and any model built from them are removed from this iPhone. This can't be undone."
        }
    }

    var buttonLabel: String {
        switch self {
        case .model: "Delete model"
        case .capture: "Delete"
        }
    }
}

// MARK: - Pieces

private struct SectionHeader: View {
    let title: String
    let count: Int
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold())
                Text("\(count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct Notice {
    let title: String
    let message: String
    var link: URL?
}

private struct ModelCard: View {
    let capture: Capture
    let metadata: CaptureMetadata?
    var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Thumbnail(url: capture.modelURL, isModel: true)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if sending { ProgressView().controlSize(.large) }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(metadata?.name ?? capture.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(10)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    private var detail: String {
        var parts = [ByteCountFormatter.string(fromByteCount: Int64(capture.modelBytes), countStyle: .file)]
        if metadata?.name != nil { parts.insert(capture.title, at: 0) }
        if sending {
            parts.append("sending to Mac…")
        } else if metadata?.sentToMac != nil {
            parts.append("sent to Mac")
        } else if let seconds = metadata?.onDevice?.seconds {
            parts.append("built in \(seconds)s")
        }
        return parts.joined(separator: " · ")
    }
}

private struct ScanRow: View {
    let capture: Capture
    let metadata: CaptureMetadata?
    let progress: Double?
    var sendProgress: Double?
    let onBuild: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(url: capture.firstPhotoURL, placeholder: "photo")
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(metadata?.name ?? capture.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(summary).font(.caption).foregroundStyle(.secondary)
                if interrupted {
                    Label("Interrupted while saving", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let progress {
                    ProgressView(value: progress) {
                        Text("Building… \(Int(progress * 100))%").font(.caption)
                    }
                }
                if let sendProgress {
                    ProgressView(value: sendProgress) {
                        Text(sendProgress == 0 ? "Preparing photos…" : "Sending to Mac… \(Int(sendProgress * 100))%").font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if progress == nil && sendProgress == nil {
                Button("Build", action: onBuild)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.trailing, 28) // room for the ⋯ menu
            }
        }
        .padding(12)
    }

    private var interrupted: Bool { metadata == nil || metadata?.interrupted == true }

    private var summary: String {
        var parts = ["\(capture.imageCount) photos"]
        if metadata?.name != nil { parts.insert(capture.title, at: 0) }
        if let passes = metadata?.passes { parts.append("\(passes) pass\(passes == 1 ? "" : "es")") }
        if metadata?.sentToMac != nil { parts.append("photos sent to Mac") }
        return parts.joined(separator: " · ")
    }
}

private struct MoreButton: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.footnote.weight(.bold))
            .frame(width: 30, height: 30)
            .background(.ultraThinMaterial, in: Circle())
            .padding(6)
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
