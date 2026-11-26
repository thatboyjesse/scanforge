import SwiftUI

/// Settings for an iPhone build, chosen before it runs. Each build is recorded with its settings
/// (capture.json `builds`) so the Build history can show which settings work best.
struct BuildSettingsView: View {
    let capture: Capture
    let onBuild: (BuildSettings) -> Void

    @Environment(CaptureStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var settings = BuildPresets.lastUsed
    @State private var presets = BuildPresets.all
    @State private var naming = false
    @State private var presetName = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(presets) { preset in
                                let selected = preset.settings == settings
                                Button(preset.name) { settings = preset.settings }
                                    .buttonStyle(.bordered)
                                    .tint(selected ? .accentColor : .secondary)
                                    .fontWeight(selected ? .semibold : .regular)
                                    .contextMenu {
                                        if !preset.builtIn {
                                            Button("Delete preset", systemImage: "trash", role: .destructive) {
                                                BuildPresets.delete(preset.name)
                                                presets = BuildPresets.all
                                            }
                                        }
                                    }
                            }
                        }
                    }
                    Button("Save as preset…", systemImage: "plus") {
                        presetName = ""
                        naming = true
                    }
                    .disabled(BuildPresets.name(for: settings) != nil)
                } header: {
                    Text("Presets")
                } footer: {
                    Text(BuildPresets.name(for: settings).map { "Using \($0)." } ?? "Custom settings. Long-press your own presets to delete them.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Sharpness")
                            Spacer()
                            Text(sharpnessLabel).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(value: $settings.sharpness, in: 0...1, step: 0.05)
                    }
                } footer: {
                    Text("Sharpens the colour texture after the build. Off keeps Apple's result; around 50% is crisp without halos.")
                }

                Section {
                    Toggle("Hard product", isOn: $settings.hardProduct)
                    Toggle("Photos in order", isOn: $settings.photosInOrder)
                    Toggle("Remove background", isOn: $settings.removeBackground)
                } footer: {
                    Text("Hard product looks harder for detail (black, shiny or plain products) and takes longer. Photos in order helps when you walked steadily around the product. Turn off Remove background only if the product gets cut off.")
                }

                Section {
                    Label("iPhone builds always use Apple's \"reduced\" detail level. For more detail, use Send photos to Mac.", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let last = store.metadata(for: capture)?.builds?.last {
                        Text("Last build: \(last.settings.summary), \(last.result) in \(last.seconds)s\(last.rating.map { $0 > 0 ? ", rated good" : ", rated bad" } ?? "").")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Build on iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Build") {
                        onBuild(settings)
                        dismiss()
                    }
                }
            }
            .alert("Save preset", isPresented: $naming) {
                TextField("Name", text: $presetName)
                Button("Save") {
                    BuildPresets.save(presetName, settings)
                    presets = BuildPresets.all
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(settings.summary)
            }
        }
    }

    private var sharpnessLabel: String {
        switch settings.sharpness {
        case 0: "Off"
        case ..<0.35: "Light · \(Int((settings.sharpness * 100).rounded()))%"
        case ..<0.7: "Mild · \(Int((settings.sharpness * 100).rounded()))%"
        default: "Strong · \(Int((settings.sharpness * 100).rounded()))%"
        }
    }
}

/// Every iPhone build with its settings, time, size and rating, newest first, with per-settings
/// totals and a CSV export, to work out the best settings and turn them into presets.
struct BuildHistoryView: View {
    @Environment(CaptureStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var csvURL: URL?

    private struct Row: Identifiable {
        let capture: Capture
        let name: String
        let build: BuildRecord
        var id: String { "\(capture.id)-\(build.date.timeIntervalSince1970)" }
    }

    private var rows: [Row] {
        store.captures.flatMap { capture in
            (store.metadata(for: capture)?.builds ?? []).map {
                Row(capture: capture, name: store.displayName(for: capture), build: $0)
            }
        }
        .sorted { $0.build.date > $1.build.date }
    }

    /// Per settings: builds, failures, good/bad ratings, average time.
    private var totals: [(summary: String, builds: Int, failed: Int, good: Int, bad: Int, seconds: Int)] {
        Dictionary(grouping: rows, by: { BuildPresets.name(for: $0.build.settings) ?? $0.build.settings.summary })
            .map { key, rows in
                let done = rows.filter { $0.build.result == "completed" }
                return (key, rows.count, rows.count - done.count,
                        rows.filter { $0.build.rating == 1 }.count, rows.filter { $0.build.rating == -1 }.count,
                        done.isEmpty ? 0 : done.map(\.build.seconds).reduce(0, +) / done.count)
            }
            .sorted { ($0.good - $0.bad, $0.builds) > ($1.good - $1.bad, $1.builds) }
    }

    var body: some View {
        NavigationStack {
            List {
                if rows.isEmpty {
                    ContentUnavailableView("No builds yet", systemImage: "cube",
                                           description: Text("Builds on iPhone are listed here with their settings."))
                } else {
                    Section("By settings (best rated first)") {
                        ForEach(totals, id: \.summary) { total in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(total.summary).font(.subheadline.weight(.semibold))
                                Text("\(total.builds) builds · \(total.failed) failed · 👍 \(total.good) 👎 \(total.bad) · avg \(total.seconds)s")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("All builds") {
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(row.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Spacer()
                                    if let rating = row.build.rating { Text(rating > 0 ? "👍" : "👎") }
                                    if row.build.result != "completed" {
                                        Text("failed").font(.caption.weight(.semibold)).foregroundStyle(.red)
                                    }
                                }
                                Text(row.build.preset.map { "\($0) · \(row.build.settings.summary)" } ?? row.build.settings.summary)
                                    .font(.caption)
                                Text("\(row.build.date.formatted(date: .abbreviated, time: .shortened)) · \(row.build.photos) photos · \(row.build.seconds)s\(row.build.bytes.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "") · \(row.build.thermal)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Build history")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let csvURL {
                        ShareLink(item: csvURL) { Label("Export CSV", systemImage: "square.and.arrow.up") }
                    }
                }
            }
            .task { csvURL = try? writeCSV() }
        }
    }

    /// One row per build, for a spreadsheet.
    private func writeCSV() throws -> URL {
        let iso = ISO8601DateFormatter()
        let quote = { (s: String) in "\"\(s.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var lines = ["date,capture,name,preset,sharpness,hard_product,photos_in_order,remove_background,result,seconds,bytes,photos,thermal,rating,error"]
        for row in rows {
            let b = row.build, s = b.settings
            lines.append([
                iso.string(from: b.date), row.capture.id, quote(row.name), quote(b.preset ?? "custom"),
                String(format: "%.2f", s.sharpness), "\(s.hardProduct)", "\(s.photosInOrder)", "\(s.removeBackground)",
                b.result, "\(b.seconds)", b.bytes.map(String.init) ?? "", "\(b.photos)", b.thermal,
                b.rating.map(String.init) ?? "", quote(b.error ?? ""),
            ].joined(separator: ","))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ScanForge build history.csv")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
