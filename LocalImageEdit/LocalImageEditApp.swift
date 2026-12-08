import SwiftUI

@main
struct LocalImageEditApp: App {
    @StateObject private var network = NetworkMonitor()
    @State private var pairing: Pairing? = PairingStore.load()

    var body: some Scene {
        WindowGroup {
            Group {
                if let pairing {
                    MainView(pairing: pairing, onUnpair: {
                        PairingStore.clear()
                        self.pairing = nil
                    })
                    .id(pairing.fingerprint + pairing.host)
                } else {
                    PairingView { new in
                        PairingStore.save(new)
                        pairing = new
                    }
                }
            }
            .environmentObject(network)
            // The Notes privacy screen over the whole app (see Settings).
            .onAppear { PrivacyCover.shared.start() }
        }
    }
}
