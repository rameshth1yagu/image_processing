import CryptoKit
import Foundation
import UIKit

enum GatewayError: LocalizedError {
    case notLocal, blocked(String), notPaired, busy, certificateMismatch, unreachable(String), server(String), badImage, galleryLocked

    var errorDescription: String? {
        switch self {
        case .notLocal: return "The PC address is not a local-network address."
        case .blocked(let why): return why
        case .notPaired: return "Pairing is no longer valid. Scan the QR code on the PC again."
        case .busy: return "The PC is busy with other edits. Try again shortly."
        case .certificateMismatch: return "The PC's security certificate doesn't match the pairing. Re-pair to continue."
        case .unreachable(let why): return "Can't reach the PC (\(why)). Is ./run.sh running, and are you on the same Wi-Fi?"
        case .server(let msg): return msg
        case .badImage: return "Couldn't read the image."
        case .galleryLocked: return "The gallery locked again."
        }
    }
}

enum Quality: String, CaseIterable, Identifiable {
    case fast, best
    var id: String { rawValue }
    var label: String { self == .fast ? "Fast (~20 s)" : "Best (~4 min)" }
}

struct GalleryItem: Identifiable, Hashable {
    let name: String
    let created: Date
    var id: String { name }
}

struct EditResult {
    let image: UIImage
    let seed: String
    let seconds: String
}

/// Progress reported while a job runs on the PC.
enum JobProgress: Equatable {
    case uploading
    case queued(ahead: Int)
    case running(elapsed: Double)
    case reconnecting
    case downloading
}

/// Talks only to the paired PC: https://<private IPv4>:<port>, certificate pinned,
/// no cellular, no caches, no cookies.
///
/// Edits run as jobs: submit, poll, download. No single connection has to stay
/// open for the whole edit, so locking the phone, switching apps or a Wi-Fi
/// blip doesn't lose the result. Polling resumes when the app comes back.
final class GatewayClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    let pairing: Pairing
    private var session: URLSession!
    private var pinFailed = false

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
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 300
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

    /// Exchanges a one-time pairing code for this phone's own device token.
    /// The PC deletes the code on first use, so a scanned QR can't be reused.
    static func pair(with invite: PairingInvite, deviceName: String) async throws -> Pairing {
        let bootstrap = GatewayClient(pairing: Pairing(host: invite.host, port: invite.port,
                                                       token: "", fingerprint: invite.fingerprint))
        var r = URLRequest(url: try bootstrap.url("/api/pair"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["code": invite.code, "name": deviceName])
        let (data, resp) = try await bootstrap.send(r)
        try bootstrap.check(resp, data)
        guard let token = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["token"] as? String,
              token.count >= 20
        else { throw GatewayError.server("Unexpected reply from the PC.") }
        return Pairing(host: invite.host, port: invite.port, token: token, fingerprint: invite.fingerprint)
    }

    func health() async throws -> Bool {
        let (data, resp) = try await send(try request("/api/health"))
        try check(resp, data)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["ok"] as? Bool ?? false
    }

    func edit(image: Data, refs: [Data], prompt: String, quality: Quality,
              progress: @escaping @MainActor (JobProgress) -> Void) async throws -> EditResult {
        await progress(.uploading)
        let jobID = try await submit(image: image, refs: refs, prompt: prompt, quality: quality)

        var lastContact = Date()
        while true {
            try await Task.sleep(for: .seconds(2))
            let status: [String: Any]
            do {
                let (data, resp) = try await send(try request("/api/jobs/\(jobID)"))
                try check(resp, data)
                status = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                lastContact = Date()
            } catch GatewayError.unreachable {
                // App was in the background or Wi-Fi blipped: keep trying for a while.
                guard Date().timeIntervalSince(lastContact) < 300 else { throw GatewayError.unreachable("lost contact for 5 minutes") }
                await progress(.reconnecting)
                continue
            }

            switch status["status"] as? String {
            case "queued":
                await progress(.queued(ahead: status["position"] as? Int ?? 0))
            case "running":
                await progress(.running(elapsed: status["elapsed"] as? Double ?? 0))
            case "done":
                await progress(.downloading)
                return try await download(jobID)
            case "error":
                throw GatewayError.server(status["error"] as? String ?? "Edit failed on the PC.")
            default:
                throw GatewayError.server("Unexpected reply from the PC.")
            }
        }
    }

    private func submit(image: Data, refs: [Data], prompt: String, quality: Quality) async throws -> String {
        struct Body: Encodable { let prompt: String; let image: String; let refs: [String]; let quality: String }
        var r = try request("/api/jobs")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Body(prompt: prompt,
                                                   image: image.base64EncodedString(),
                                                   refs: refs.map { $0.base64EncodedString() },
                                                   quality: quality.rawValue))
        let (data, resp) = try await send(r)
        try check(resp, data)
        guard let id = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String,
              !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else { throw GatewayError.server("Unexpected reply from the PC.") }
        return id
    }

    private func download(_ jobID: String) async throws -> EditResult {
        var attempts = 0
        while true {
            do {
                let (data, resp) = try await send(try request("/api/jobs/\(jobID)/image"))
                try check(resp, data)
                guard let img = UIImage(data: data) else { throw GatewayError.badImage }
                let h = resp as? HTTPURLResponse
                return EditResult(image: img,
                                  seed: h?.value(forHTTPHeaderField: "X-Seed") ?? "",
                                  seconds: h?.value(forHTTPHeaderField: "X-Elapsed") ?? "")
            } catch GatewayError.unreachable where attempts < 60 {
                attempts += 1
                try await Task.sleep(for: .seconds(3))
            }
        }
    }

    // MARK: hidden gallery

    enum UnlockResult { case unlocked(key: String), wrongPassword, lockedOut(seconds: Int) }

    /// The password is checked on the PC, never in the app.
    func unlockGallery(password: String) async throws -> UnlockResult {
        var r = try request("/api/gallery/unlock")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["password": password])
        let (data, resp) = try await send(r)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if (resp as? HTTPURLResponse)?.statusCode == 403 {
            let wait = obj["retry_after"] as? Int ?? 0
            return wait > 0 ? .lockedOut(seconds: wait) : .wrongPassword
        }
        try check(resp, data)
        guard let key = obj["key"] as? String else { throw GatewayError.server("Unexpected reply from the PC.") }
        return .unlocked(key: key)
    }

    func galleryList(key: String) async throws -> [GalleryItem] {
        var r = try request("/api/gallery")
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        let obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let list = obj["images"] as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard let name = d["name"] as? String else { return nil }
            let created = Date(timeIntervalSince1970: d["created"] as? Double ?? Double(d["created"] as? Int ?? 0))
            return GalleryItem(name: name, created: created)
        }
    }

    func galleryImage(_ item: GalleryItem, key: String, thumbnail: Bool) async throws -> UIImage {
        let safe = item.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "."])) ?? ""
        var r = try request("/api/gallery/\(safe)" + (thumbnail ? "/thumb" : ""))
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        guard let img = UIImage(data: data) else { throw GatewayError.badImage }
        return img
    }

    /// Permanently deletes one edited photo from the PC.
    func deleteGalleryImage(_ item: GalleryItem, key: String) async throws {
        let safe = item.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "."])) ?? ""
        var r = try request("/api/gallery/\(safe)")
        r.httpMethod = "DELETE"
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return }  // already gone
        try checkGallery(resp, data)
    }

    /// 403 on a gallery call means the unlock expired.
    private func checkGallery(_ resp: URLResponse, _ data: Data) throws {
        if (resp as? HTTPURLResponse)?.statusCode == 403 { throw GatewayError.galleryLocked }
        try check(resp, data)
    }

    // MARK: plumbing

    private func send(_ r: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: r)
        } catch let e as URLError {
            if pinFailed || e.code == .serverCertificateUntrusted || e.code == .serverCertificateHasUnknownRoot {
                throw GatewayError.certificateMismatch
            }
            throw GatewayError.unreachable(e.localizedDescription)
        }
    }

    private func check(_ resp: URLResponse, _ data: Data) throws {
        guard let h = resp as? HTTPURLResponse else { throw GatewayError.server("No response") }
        switch h.statusCode {
        case 200, 202: return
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
        else { pinFailed = true; return (.cancelAuthenticationChallenge, nil) }
        let der = SecCertificateCopyData(leaf) as Data
        let fp = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        guard fp == pairing.fingerprint else { pinFailed = true; return (.cancelAuthenticationChallenge, nil) }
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
