import SwiftUI

/// Rebuild a scan's photos on the Mac with another detail level or "hard product" mode. Opens by
/// itself when a Mac build fails; also in the ⋯ menu of scans whose photos were sent.
struct RetryOnMacView: View {
    let capture: Capture
    /// The Mac's reason, when this opened because a build failed.
    var failure: String?
    let onRetry: (MacUpload.Detail, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var detail = MacUpload.Detail.medium
    @State private var hardProduct = true

    var body: some View {
        NavigationStack {
            Form {
                if let failure {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("The Mac couldn't build it.").font(.headline)
                                Text(failure).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    } footer: {
                        Text("Black, shiny or plain products often fail at first. Hard product mode usually fixes it.")
                    }
                }

                Section("Detail") {
                    Picker("Detail", selection: $detail) {
                        ForEach(MacUpload.Detail.allCases) { level in
                            VStack(alignment: .leading) {
                                Text(level.title)
                                Text(level.explanation).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(level)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    Toggle("Hard product", isOn: $hardProduct)
                } footer: {
                    Text("Looks harder for detail in the photos. Use it for black, shiny, see-through or plain products. Takes longer.")
                }
            }
            .navigationTitle("Retry on Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Retry") {
                        onRetry(detail, hardProduct)
                        dismiss()
                    }
                }
            }
        }
    }
}
