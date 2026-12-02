import Foundation
import Security

/// Saved connection to the PC. `token` is this phone's own device token,
/// issued by the PC in exchange for a one-time pairing code.
struct Pairing: Equatable {
    let host: String
    let port: Int
    let token: String
    let fingerprint: String  // lowercase hex SHA-256 of the server certificate (DER)
}

/// What the QR code printed by pair.sh contains:
/// localedit://pair?h=<LAN IP>&p=<port>&c=<one-time code>&f=<sha256 of TLS cert>
/// The code works for one scan only, within 10 minutes.
struct PairingInvite: Equatable {
    let host: String
    let port: Int
    let code: String
    let fingerprint: String

    static func parse(_ text: String) -> PairingInvite? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme == "localedit", comps.host == "pair" else { return nil }
        var q: [String: String] = [:]
        for item in comps.queryItems ?? [] { q[item.name] = item.value }
        guard let host = q["h"], LocalNetwork.isPrivateIPv4(host),
              let port = q["p"].flatMap(Int.init), (1...65535).contains(port),
              let code = q["c"], code.count >= 20,
              let fp = q["f"]?.lowercased(), fp.count == 64, fp.allSatisfy(\.isHexDigit)
        else { return nil }
        return PairingInvite(host: host, port: port, code: code, fingerprint: fp)
    }
}

enum LocalNetwork {
    /// True only for RFC1918 / link-local IPv4 literals – never a hostname or public IP.
    static func isPrivateIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let o = parts.compactMap { UInt8($0) }
        guard o.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return false }
        switch (o[0], o[1]) {
        case (10, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (169, 254): return true
        default: return false
        }
    }
}

/// Host/port/fingerprint in UserDefaults; the token in the Keychain,
/// stored "this device only" so it is never synced to iCloud Keychain.
enum PairingStore {
    private static let defaults = UserDefaults.standard
    private static let service = "LocalImageEdit.gatewayToken"

    static func load() -> Pairing? {
        guard let host = defaults.string(forKey: "host"),
              let fp = defaults.string(forKey: "fingerprint"),
              let token = readToken() else { return nil }
        return Pairing(host: host, port: defaults.integer(forKey: "port"), token: token, fingerprint: fp)
    }

    static func save(_ p: Pairing) {
        defaults.set(p.host, forKey: "host")
        defaults.set(p.port, forKey: "port")
        defaults.set(p.fingerprint, forKey: "fingerprint")
        writeToken(p.token)
    }

    static func clear() {
        ["host", "port", "fingerprint"].forEach(defaults.removeObject(forKey:))
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "default"]
    }

    private static func readToken() -> String? {
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeToken(_ token: String) {
        SecItemDelete(baseQuery() as CFDictionary)
        var q = baseQuery()
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
