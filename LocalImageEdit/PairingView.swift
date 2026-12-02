import SwiftUI
import UIKit
import VisionKit

struct PairingView: View {
    let onPaired: (Pairing) -> Void
    @EnvironmentObject private var network: NetworkMonitor
    @State private var showScanner = false
    @State private var link = ""
    @State private var status: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Pair this iPhone with the image editor on your PC. Edits happen only on the PC, over your Wi-Fi.")
                    Text("On the PC, run **/opt/localedit/pair.sh** to show a pairing QR code. Each code works for one scan only, within 10 minutes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let why = network.blockReason {
                    Section { Label(why, systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                }
                Section("Scan") {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan QR code", systemImage: "qrcode.viewfinder")
                    }
                    .disabled(!(DataScannerViewController.isSupported && DataScannerViewController.isAvailable))
                }
                Section("Or paste the pairing link") {
                    TextField("localedit://pair?…", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Button("Paste from clipboard") { link = UIPasteboard.general.string ?? "" }
                    Button("Pair") { attempt(link) }.disabled(link.isEmpty || working)
                }
                if working { ProgressView("Checking connection…") }
                if let status { Text(status).foregroundStyle(.red) }
            }
            .navigationTitle("Local Edit")
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    showScanner = false
                    attempt(code)
                }
                .ignoresSafeArea()
            }
        }
    }

    private func attempt(_ text: String) {
        guard let invite = PairingInvite.parse(text) else {
            status = "That isn't a pairing code from your PC. Run pair.sh on the PC to make a new one."
            return
        }
        if let why = network.blockReason { status = why; return }
        working = true
        status = nil
        link = ""
        Task {
            defer { working = false }
            do {
                let pairing = try await GatewayClient.pair(with: invite, deviceName: UIDevice.current.name)
                onPaired(pairing)
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        if !vc.isScanning { try? vc.startScanning() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let s = code.payloadStringValue,
                   s.hasPrefix("localedit://"), !done {
                    done = true
                    dataScanner.stopScanning()
                    onCode(s)
                }
            }
        }
    }
}
