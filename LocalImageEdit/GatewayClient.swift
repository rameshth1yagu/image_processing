import CryptoKit
import Foundation
import UIKit

enum GatewayError: LocalizedError {
    case notLocal, blocked(String), notPaired, busy, certificateMismatch, server(String), badImage

    var errorDescription: String? {
        switch self {
        case .notLocal: return "The PC address is not a local-network address."
        case .blocked(let why): return why
        case .notPaired: return "Pairing is no longer valid. Scan the QR code on the PC again."
        case .busy: return "The PC is busy with another edit. Try again shortly."
        case .certificateMismatch: return "The PC's security certificate doesn't match the pairing. Re-pair to continue."
        case .server(let msg): return msg
        case .badImage: return "Couldn't read the image."
        }
    }
}

enum Quality: String, CaseIterable, Identifiable {
    case fast, best
    var id: String { rawValue }
    var label: String { self == .fast ? "Fast (~15 s)" : "Best (~2 min)" }
}

struct EditResult {
    let image: UIImage
    let seed: String
    let seconds: String
}

/// Talks only to the paired PC: https://<private IPv4>:<port>, certificate pinned,
/// no cellular, no caches, no cookies.
final class GatewayClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    let pairing: Pairing
    private var session: URLSession!

    init(pairing: Pairing) {
        self.pairing = pairing
        super.init()
        let c = URLSessionConfiguration.ephemeral
        c.allowsCellularAccess = false
        c.allowsExpensiveNetworkAccess = false
        c.waitsForConnectivity = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 900
        c.timeoutIntervalForResource = 900
        session = URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    private func url(_ path: String) throws -> URL {
        guard LocalNetwork.isPrivateIPv4(pairing.host),
              let u = URL(string: "https://\(pairing.host):\(pairing.port)\(path)") else { throw GatewayError.notLocal }
        return u
    }

    private func request(_ path: String) throws -> URLRequest {
        var r = URLRequest(url: try url(path))
        r.setValue("Bearer \(pairing.token)", forHTTPHeaderField: "Authorization")
        return r
    }

    // MARK: API

    func health() async throws -> Bool {
        let (data, resp) = try await send(try request("/api/health"))
        try check(resp, data)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["ok"] as? Bool ?? false
    }

    func edit(image: Data, refs: [Data], prompt: String, quality: Quality) async throws -> EditResult {
        struct Body: Encodable { let prompt: String; let image: String; let refs: [String]; let quality: String }
        var r = try request("/api/edit")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Body(prompt: prompt,
                                                   image: image.base64EncodedString(),
                                                   refs: refs.map { $0.base64EncodedString() },
                                                   quality: quality.rawValue))
        let (data, resp) = try await send(r)
        try check(resp, data)
        guard let img = UIImage(data: data) else { throw GatewayError.badImage }
        let h = resp as? HTTPURLResponse
        return EditResult(image: img,
                          seed: h?.value(forHTTPHeaderField: "X-Seed") ?? "",
                          seconds: h?.value(forHTTPHeaderField: "X-Elapsed") ?? "")
    }

    // MARK: plumbing

    private func send(_ r: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: r)
        } catch let e as URLError where e.code == .cancelled || e.code == .serverCertificateUntrusted
                                      || e.code == .secureConnectionFailed {
            throw GatewayError.certificateMismatch
        } catch let e as URLError {
            throw GatewayError.server("Can't reach the PC (\(e.localizedDescription)). Is ./run.sh running and are you on the same Wi-Fi?")
        }
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse else { throw GatewayError.server("No response") }
        switch h.statusCode {
        case 200: return
        case 401: throw GatewayError.notPaired
        case 503: throw GatewayError.busy
        default:
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw GatewayError.server(msg ?? "PC returned error \(h.statusCode)")
        }
    }

    /// Certificate pinning: accept the TLS connection only if the server certificate's
    /// SHA-256 matches the fingerprint from the pairing QR code.
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == pairing.host,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return (.cancelAuthenticationChallenge, nil) }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        guard fp == pairing.fingerprint else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

enum ImagePrep {
    /// Re-encodes to JPEG (max 2048 px), fixing orientation and dropping all
    /// metadata (GPS location, camera info) before upload.
    static func jpeg(_ image: UIImage, maxSide: CGFloat = 2048) -> Data? {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return nil }
        let scale = min(1, maxSide / max(s.width, s.height))
        let target = CGSize(width: floor(s.width * scale), height: floor(s.height * scale))
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        let out = UIGraphicsImageRenderer(size: target, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return out.jpegData(compressionQuality: 0.9)
    }
}
