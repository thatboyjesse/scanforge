import SwiftUI

/// Where to send built models (temporary Wi-Fi transfer, see MacUpload).
struct MacSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = MacUpload.address
    @State private var testing = false
    @State private var result: Result<String, Error>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.20:3000", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: address) { result = nil }
                } header: {
                    Text("Mac address")
                } footer: {
                    Text("On the Mac, run `npm run dev` in web/ and open localhost:3000. The address is shown at the top right of that page. The iPhone and the Mac must be on the same Wi-Fi.")
                }

                Section {
                    Button {
                        test()
                    } label: {
                        HStack {
                            Text("Test connection")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(address.isEmpty || testing)

                    switch result {
                    case .success(let name):
                        Label("Connected to \(name)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failure(let error):
                        Label(error.localizedDescription, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                            .font(.footnote)
                    case nil:
                        EmptyView()
                    }
                }
            }
            .navigationTitle("Send to Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        MacUpload.address = address
                        dismiss()
                    }
                    .disabled(address.isEmpty)
                }
            }
        }
    }

    private func test() {
        testing = true
        Task {
            do {
                result = .success(try await MacUpload.ping(address))
                MacUpload.address = address
            } catch {
                result = .failure(error)
            }
            testing = false
        }
    }
}
