import SwiftUI

/// Where to send built models (temporary Wi-Fi transfer, see MacUpload).
struct MacSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = MacUpload.address
    @State private var testing = false
    @State private var result: Result<String, Error>?
    @State private var scanning = false
    @State private var scanError: String?

    var body: some View {
        NavigationStack {
            Form {
                if QRScannerView.isAvailable {
                    Section {
                        Button("Scan QR code on the Mac", systemImage: "qrcode.viewfinder") { scanning = true }
                    } footer: {
                        Text("Open localhost:3000 on the Mac and scan the code at the top right.")
                    }
                }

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

                if let scanError {
                    Label(scanError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.footnote)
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
            .sheet(isPresented: $scanning) {
                NavigationStack {
                    QRScannerView { code in
                        scanning = false
                        if let found = MacUpload.address(fromQR: code) {
                            scanError = nil
                            address = found
                            test()
                        } else {
                            scanError = "That QR code isn't the Mac's. Scan the one at the top right of the test bench."
                        }
                    }
                    .ignoresSafeArea()
                    .navigationTitle("Scan the Mac's QR code")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { scanning = false }
                        }
                    }
                }
            }
            // Opened from a scanned link (or with an address saved): check it straight away.
            .task {
                if !address.isEmpty && result == nil { test() }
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
