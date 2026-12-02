import Foundation
import Network

/// Tracks whether the phone is on Wi-Fi and whether a VPN is active.
/// Edits are only allowed on Wi-Fi with no VPN, so traffic to the PC
/// cannot be routed over cellular or through a VPN tunnel to the internet.
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var onWiFi = false
    @Published private(set) var vpnActive = false

    private let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
    private let any = NWPathMonitor()
    private let queue = DispatchQueue(label: "net.monitor")

    init() {
        wifi.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.onWiFi = ok }
        }
        any.pathUpdateHandler = { [weak self] path in
            // VPN tunnels (utun/ipsec) show up as interface type .other.
            let vpn = path.usesInterfaceType(.other)
            Task { @MainActor in self?.vpnActive = vpn }
        }
        wifi.start(queue: queue)
        any.start(queue: queue)
    }

    deinit {
        wifi.cancel()
        any.cancel()
    }

    var blockReason: String? {
        if !onWiFi { return "Connect to your home Wi-Fi. Cellular is never used." }
        if vpnActive { return "Turn off VPN. Traffic could leave your local network through it." }
        return nil
    }
}
