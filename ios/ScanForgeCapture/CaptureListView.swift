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
    /// Send to Mac progress per capture: preparing, uploading, then the Mac's pipeline.
    @State private var sending: [Capture.ID: Transfer] = [:]
    @State private var showingMacSettings = false
    @State private var notice: Notice?
    @State private var renaming: Capture?
    @State private var lightingFor: Capture?
    @State private var retrying: RetryRequest?
    @State private var buildSettingsFor: Capture?
    @State private var showingHistory = false
    @AppStorage(CaptureMetadata.overCaptureKey) private var overCapture = true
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
                        Button("Build history", systemImage: "list.bullet.rectangle") { showingHistory = true }
                        Section("Next capture") {
                            Toggle(isOn: $overCapture) {
                                Label("Over-capture", systemImage: "photo.stack")
                                Text("Extra photos for Mac builds; bigger uploads")
                            }
                        }
                        Button("Share diagnostics", systemImage: "stethoscope") { shareDiagnostics() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("New capture", systemImage: "camera.viewfinder") { capturing = true }
                }
            }
            .refreshable {
                store.reload()
                await syncThumbnails()
            }
            .task { await syncThumbnails() }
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
            .sheet(item: $buildSettingsFor) { capture in
                BuildSettingsView(capture: capture) { settings in runBuild(capture, settings: settings) }
                    .environment(store)
            }
            .sheet(isPresented: $showingHistory) {
                BuildHistoryView().environment(store)
            }
            .sheet(item: $retrying) { request in
                RetryOnMacView(capture: request.capture, failure: request.failure) { detail, hard in
                    retryOnMac(request.capture, detail: detail, hardProduct: hard)
                }
            }
            .sheet(item: $lightingFor) { capture in
                LightingView(capture: capture)
                    .environment(store)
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
                    ModelCard(capture: capture, metadata: store.metadata(for: capture), transfer: sending[capture.id])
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
                        transfer: sending[capture.id],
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
        Button("Lighting…", systemImage: "sun.max") { lightingFor = capture }
        Button("Build again…", systemImage: "arrow.triangle.2.circlepath") { build(capture) }
            .disabled(building[capture.id] != nil || capture.imageCount == 0)
        if store.metadata(for: capture)?.builds?.last?.result == "completed" {
            let rating = store.metadata(for: capture)?.builds?.last?.rating
            Menu("Rate this build", systemImage: "hand.thumbsup") {
                Button("Good", systemImage: rating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup") {
                    store.rateLatestBuild(of: capture, rating == 1 ? nil : 1)
                }
                Button("Bad", systemImage: rating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
                    store.rateLatestBuild(of: capture, rating == -1 ? nil : -1)
                }
            }
        }
        Menu("Download", systemImage: "arrow.down.circle") {
            ForEach(MacUpload.DownloadFormat.allCases) { format in
                Button(format.title, systemImage: format.systemImage) { download(capture, format) }
            }
            Divider()
            Button("Phone model (.usdz)", systemImage: "iphone") { sharePhoneModel(capture) }
        }
        .disabled(sending[capture.id] != nil)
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
        if store.metadata(for: capture)?.sentToMac != nil {
            Button("Lighting…", systemImage: "sun.max") { lightingFor = capture }
            Button("Retry on Mac…", systemImage: "arrow.clockwise") { retrying = RetryRequest(capture: capture) }
                .disabled(sending[capture.id] != nil)
            Menu("Download from Mac", systemImage: "arrow.down.circle") {
                ForEach(MacUpload.DownloadFormat.allCases) { format in
                    Button(format.title, systemImage: format.systemImage) { download(capture, format) }
                }
            }
            .disabled(sending[capture.id] != nil)
        }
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

    /// Fetch the finished product from the Mac, then offer it in the share sheet (Save to Files, AirDrop…).
    private func download(_ capture: Capture, _ format: MacUpload.DownloadFormat) {
        guard MacUpload.baseURL() != nil else {
            showingMacSettings = true
            return
        }
        sending[capture.id] = Transfer(phase: .downloading, label: "Preparing \(format.title) on the Mac…")
        Diagnostics.shared.log("download.begin", ["id": capture.id, "format": format.rawValue])
        Task {
            do {
                let file = try await MacUpload.download(capture, format) { fraction in
                    Task { @MainActor in
                        guard sending[capture.id] != nil else { return }
                        sending[capture.id] = Transfer(
                            phase: .downloading, fraction: fraction, label: "Downloading… \(Int(fraction * 100))%")
                    }
                }
                Diagnostics.shared.log("download.end", ["id": capture.id, "format": format.rawValue, "file": file.lastPathComponent])
                sending[capture.id] = nil
                shareURL = file
            } catch {
                Diagnostics.shared.error("download.failed", error, ["id": capture.id, "format": format.rawValue])
                sending[capture.id] = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Pull lit thumbnails made on the bench for captures that are on the Mac.
    private func syncThumbnails() async {
        let sent = store.captures.filter { store.metadata(for: $0)?.sentToMac != nil }
        guard !sent.isEmpty, MacUpload.baseURL() != nil else { return }
        let updated = await withTaskGroup(of: Bool.self) { group in
            for capture in sent { group.addTask { await MacUpload.syncThumbnail(for: capture) } }
            return await group.reduce(false) { $0 || $1 }
        }
        if updated { store.reload() }
    }

    /// The phone's own model.usdz (raw, not cleaned up), named after the product.
    private func sharePhoneModel(_ capture: Capture) {
        let name = store.displayName(for: capture).replacingOccurrences(of: "/", with: "-")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Share-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("\(name) (iPhone).usdz")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: capture.modelURL, to: file)
            shareURL = file
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sendToMac(_ capture: Capture, _ content: MacUpload.Content) {
        guard MacUpload.baseURL() != nil else {
            showingMacSettings = true
            return
        }
        sending[capture.id] = Transfer(phase: .preparing, label: content == .photos ? "Preparing photos…" : "Preparing model…")
        // Auto-lock would suspend the upload.
        UIApplication.shared.isIdleTimerDisabled = true
        Diagnostics.shared.log("sendToMac.begin", ["id": capture.id, "kind": content.rawValue, "mac": MacUpload.address])
        Task {
            do {
                let link = try await MacUpload.send(capture, content) { fraction in
                    Task { @MainActor in
                        // Late callbacks must not overwrite the processing phase.
                        guard let current = sending[capture.id], current.phase != .processing else { return }
                        sending[capture.id] = Transfer(
                            phase: .uploading, fraction: fraction, label: "Uploading to Mac… \(Int(fraction * 100))%")
                    }
                }
                if var metadata = store.metadata(for: capture) {
                    metadata.sentToMac = Date()
                    try? store.save(metadata, for: capture)
                }
                Diagnostics.shared.log("sendToMac.uploaded", ["id": capture.id, "kind": content.rawValue])
                sending[capture.id] = Transfer(phase: .processing, fraction: 0, label: "Processing on Mac…")
                // Only uploads need the screen awake; the Mac carries on without us.
                if sending.values.allSatisfy({ $0.phase == .processing }) {
                    UIApplication.shared.isIdleTimerDisabled = false
                }
                let result = await followMac(capture)
                Diagnostics.shared.log("sendToMac.end", ["id": capture.id, "state": result?.state ?? "unknown"])
                switch result?.state {
                case "done":
                    notice = Notice(title: "Ready on the Mac", message: "\(store.displayName(for: capture)) is cleaned up and ready in the test bench.", link: link)
                case "qc-failed":
                    notice = Notice(title: "Built, but it failed the quality checks", message: "The test bench shows which checks failed.", link: link)
                case "failed" where content == .photos:
                    // Offer other settings straight away; this is how hard products get built.
                    retrying = RetryRequest(capture: capture, failure: result?.error)
                case "failed":
                    errorMessage = "The Mac couldn't process \(store.displayName(for: capture)). \(result?.error ?? "The test bench shows the log.")"
                default:
                    notice = Notice(title: "Sent to Mac", message: "The upload finished, but the app lost track of the Mac's progress. Check the test bench.", link: link)
                }
                store.reload()
            } catch {
                Diagnostics.shared.error("sendToMac.failed", error, ["id": capture.id])
                errorMessage = error.localizedDescription
            }
            sending[capture.id] = nil
            if !sending.values.contains(where: { $0.phase != .processing }) {
                UIApplication.shared.isIdleTimerDisabled = false
            }
        }
    }

    /// Rebuild a scan's photos on the Mac with other settings, following its progress like a send.
    private func retryOnMac(_ capture: Capture, detail: MacUpload.Detail, hardProduct: Bool) {
        sending[capture.id] = Transfer(phase: .processing, fraction: 0, label: "Starting on Mac…")
        Diagnostics.shared.log("retryOnMac.begin", ["id": capture.id, "detail": detail.rawValue, "hard": "\(hardProduct)"])
        Task {
            do {
                try await MacUpload.retry(capture, detail: detail, hardProduct: hardProduct)
                let result = await followMac(capture)
                Diagnostics.shared.log("retryOnMac.end", ["id": capture.id, "state": result?.state ?? "unknown"])
                let link = MacUpload.baseURL()?.appendingPathComponent("scan/output/\(capture.id)")
                switch result?.state {
                case "done":
                    notice = Notice(title: "Ready on the Mac", message: "\(store.displayName(for: capture)) built at \(detail.title.lowercased()) detail.", link: link)
                case "qc-failed":
                    notice = Notice(title: "Built, but it failed the quality checks", message: "The test bench shows which checks failed.", link: link)
                case "failed":
                    sending[capture.id] = nil
                    retrying = RetryRequest(capture: capture, failure: result?.error)
                default:
                    notice = Notice(title: "Retry started", message: "The app lost track of the Mac's progress. Check the test bench.", link: link)
                }
            } catch {
                Diagnostics.shared.error("retryOnMac.failed", error, ["id": capture.id])
                errorMessage = error.localizedDescription
            }
            sending[capture.id] = nil
        }
    }

    /// Poll the Mac until its pipeline finishes this upload, updating the progress bar.
    /// Nil if the Mac stops answering.
    private func followMac(_ capture: Capture) async -> MacUpload.RemoteStatus? {
        var misses = 0
        let deadline = Date().addingTimeInterval(20 * 60)
        while Date() < deadline {
            try? await Task.sleep(for: .seconds(2))
            guard let status = try? await MacUpload.status(of: capture.id) else {
                misses += 1
                if misses >= 5 { return nil }
                continue
            }
            misses = 0
            guard status.state == "processing" else { return status }
            let fraction = status.progress ?? 0
            sending[capture.id] = Transfer(
                phase: .processing, fraction: fraction,
                label: "\(status.stage ?? "Processing on Mac") · \(Int(fraction * 100))%")
        }
        return nil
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

    /// Build asks for settings first (BuildSettingsView), then runs.
    private func build(_ capture: Capture) {
        guard building[capture.id] == nil else { return }
        buildSettingsFor = capture
    }

    private func runBuild(_ capture: Capture, settings: BuildSettings) {
        guard building[capture.id] == nil else { return }
        building[capture.id] = 0
        BuildPresets.lastUsed = settings
        let started = Date()
        let preset = BuildPresets.name(for: settings)
        let thermal = DeviceReport.thermalStateName(ProcessInfo.processInfo.thermalState)
        Diagnostics.shared.begin("build", [
            "id": capture.id, "photos": "\(capture.imageCount)", "settings": settings.summary, "preset": preset ?? "custom",
        ])
        Task {
            var record = BuildRecord(
                date: started, settings: settings, preset: preset, result: "completed",
                seconds: 0, bytes: nil, photos: capture.imageCount, thermal: thermal)
            // Building again: set the current model aside (the session won't overwrite it) and put it
            // back if the new build fails.
            let previous = capture.folder.appendingPathComponent("model.previous.usdz")
            try? FileManager.default.removeItem(at: previous)
            if capture.hasModel { try? FileManager.default.moveItem(at: capture.modelURL, to: previous) }
            do {
                try await OnDeviceReconstruction.build(capture, settings: settings) { building[capture.id] = $0 }
                try? FileManager.default.removeItem(at: previous)
                try? FileManager.default.removeItem(at: capture.thumbnailURL) // was a shot of the previous model
                record.seconds = Int(Date().timeIntervalSince(started))
                record.bytes = capture.modelBytes
                Diagnostics.shared.end("build", [
                    "result": "completed", "id": capture.id,
                    "seconds": "\(record.seconds)", "bytes": "\(capture.modelBytes)",
                ])
                var metadata = store.metadataOrNew(for: capture)
                metadata.onDevice = .init(seconds: record.seconds, bytes: capture.modelBytes)
                try? store.save(metadata, for: capture)
            } catch {
                if FileManager.default.fileExists(atPath: previous.path) {
                    try? FileManager.default.removeItem(at: capture.modelURL)
                    try? FileManager.default.moveItem(at: previous, to: capture.modelURL)
                }
                record.result = "failed"
                record.seconds = Int(Date().timeIntervalSince(started))
                record.error = error.localizedDescription
                Diagnostics.shared.error("build.failed", error, ["id": capture.id, "progress": "\(building[capture.id] ?? 0)"])
                Diagnostics.shared.end("build", ["result": "failed"], level: .error)
                errorMessage = error.localizedDescription
            }
            store.record(record, for: capture)
            store.reload()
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

private struct RetryRequest: Identifiable {
    let capture: Capture
    var failure: String?
    var id: String { capture.id }
}

private struct Notice {
    let title: String
    let message: String
    var link: URL?
}

/// One Send to Mac in progress.
struct Transfer: Equatable {
    enum Phase { case preparing, uploading, processing, downloading }
    var phase: Phase
    /// 0...1, or nil while zipping (no progress available).
    var fraction: Double?
    var label: String
}

/// Progress bar + label for a Send to Mac.
private struct TransferBar: View {
    let transfer: Transfer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fraction = transfer.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView(value: 0).opacity(0.4) // empty track while preparing
            }
            Text(transfer.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .tint(transfer.phase == .processing ? .green : transfer.phase == .downloading ? .blue : .accentColor)
        .animation(.easeOut(duration: 0.3), value: transfer.fraction)
    }
}

private struct ModelCard: View {
    let capture: Capture
    let metadata: CaptureMetadata?
    var transfer: Transfer?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Thumbnail(url: capture.hasThumbnail ? capture.thumbnailURL : capture.modelURL, isModel: true)
                .aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 2) {
                Text(metadata?.name ?? capture.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let transfer {
                    TransferBar(transfer: transfer).padding(.top, 4)
                } else {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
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
        if metadata?.sentToMac != nil {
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
    var transfer: Transfer?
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
                if let transfer {
                    TransferBar(transfer: transfer)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if progress == nil && transfer == nil {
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
        if metadata?.overCapture == false { parts.append("no over-capture") }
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
