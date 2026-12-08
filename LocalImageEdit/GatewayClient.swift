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
        case .busy: return "The PC is busy with other jobs. Try again shortly."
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
    /// The PC runs the app's Fast as 480p 4-step and Best as 720p 4-step.
    var videoLabel: String { self == .fast ? "Fast 480p" : "Best 720p" }
}

struct GalleryItem: Identifiable, Hashable {
    let name: String
    let created: Date
    var id: String { name }
}

struct VideoItem: Identifiable, Hashable {
    let name: String
    let created: Date
    let seconds: Double
    let parts: Int
    var id: String { name }
}

struct HealthInfo {
    let ok: Bool
    let video: Bool          // video models installed on the PC
    let videoMaxSeconds: Int
    let text: Bool           // a text model is installed on the PC
    let textModels: [TextModel]
    let textDefault: String?
}

/// A text model installed on the PC.
struct TextModel: Identifiable, Hashable {
    let id: String           // "hermes", "qwen"
    let name: String
    /// Shown before the PC has said what it has.
    static let known = [TextModel(id: "hermes", name: "Hermes 3 (Llama 3.1 8B)"),
                        TextModel(id: "qwen", name: "Qwen3 4B Instruct")]
}

/// A text written in the Prompt tab, kept in the hidden album on the PC.
struct TextItem: Identifiable, Hashable {
    let id: String
    let created: Date
    let topic: String
    let kind: TextKind
    let model: String
    let words: Int
    let text: String

    /// Typed in the Image or Video tab (not written by a model).
    var isTyped: Bool { model == "typed" }
    var modelName: String { isTyped ? "Typed" : TextModel.known.first { $0.id == model }?.name ?? model }
}

/// What the Prompt tab writes from a few words.
enum TextKind: String, CaseIterable, Identifiable {
    case text, image, video
    var id: String { rawValue }
    var label: String {
        switch self {
        case .text: return "Text"
        case .image: return "Image prompt"
        case .video: return "Video prompt"
        }
    }
}

/// What a new video job starts from.
enum VideoSource {
    case image(Data)                         // a new 5-second video from a photo
    case extendJob(String)                   // +5 s on the video an earlier job made
    case extendAlbum(name: String, key: String)  // +5 s on a video from the hidden album
}

struct VideoResult {
    let fileURL: URL          // temporary local copy, deleted when no longer shown
    let jobID: String
    let seconds: Double
    let parts: Int
    let canExtend: Bool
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

    func healthInfo() async throws -> HealthInfo {
        let (data, resp) = try await send(try request("/api/health"))
        try check(resp, data)
        let obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return HealthInfo(ok: obj["ok"] as? Bool ?? false,
                          video: obj["video"] as? Bool ?? false,
                          videoMaxSeconds: obj["video_max_seconds"] as? Int ?? 20,
                          text: obj["text"] as? Bool ?? false,
                          textModels: (obj["text_models"] as? [[String: Any]] ?? []).compactMap { d in
                              guard let id = d["id"] as? String else { return nil }
                              return TextModel(id: id, name: d["name"] as? String ?? id)
                          },
                          textDefault: obj["text_default"] as? String)
    }

    // MARK: text

    /// Writes about `words` words from a few words, with the PC's local text
    /// model. The words and the result exist only on the phone and the PC.
    /// The PC also keeps the result in the hidden album.
    func writeText(_ topic: String, kind: TextKind, words: Int, model: String?,
                   progress: @escaping @MainActor (JobProgress) -> Void) async throws -> String {
        var r = try request("/api/jobs")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["kind": "text", "prompt": topic, "mode": kind.rawValue, "words": words]
        if let model { body["model"] = model }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await send(r)
        try check(resp, data)
        let status = try await waitForJob(try jobID(from: data), progress: progress)
        guard let text = status["text"] as? String, !text.isEmpty else {
            throw GatewayError.server("The PC returned no text. Try again.")
        }
        return text
    }

    /// Texts kept in the hidden album, newest first.
    func textList(key: String) async throws -> [TextItem] {
        var r = try request("/api/texts")
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        let obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (obj["texts"] as? [[String: Any]] ?? []).compactMap { d in
            guard let id = d["id"] as? String, let text = d["text"] as? String else { return nil }
            return TextItem(id: id,
                            created: Date(timeIntervalSince1970: d["created"] as? Double ?? Double(d["created"] as? Int ?? 0)),
                            topic: d["topic"] as? String ?? "",
                            kind: TextKind(rawValue: d["kind"] as? String ?? "") ?? .text,
                            model: d["model"] as? String ?? "",
                            words: d["words"] as? Int ?? 0,
                            text: text)
        }
    }

    /// Permanently deletes one kept text from the PC.
    func deleteText(_ item: TextItem, key: String) async throws {
        var r = try request("/api/texts/\(Self.safe(item.id))")
        r.httpMethod = "DELETE"
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return }  // already gone
        try checkGallery(resp, data)
    }

    func health() async throws -> Bool { try await healthInfo().ok }

    /// `savePrompt`: the PC also keeps the typed prompt in the hidden album's Prompts list.
    func edit(image: Data, refs: [Data], prompt: String, quality: Quality, savePrompt: Bool = false,
              progress: @escaping @MainActor (JobProgress) -> Void) async throws -> EditResult {
        await progress(.uploading)
        let jobID = try await submit(image: image, refs: refs, prompt: prompt, quality: quality, savePrompt: savePrompt)
        _ = try await waitForJob(jobID, progress: progress)
        await progress(.downloading)
        return try await download(jobID)
    }

    /// Polls a job until it is done. Only failed polls count toward giving up, so
    /// time the app spends suspended in the background never counts.
    private func waitForJob(_ jobID: String,
                            progress: @escaping @MainActor (JobProgress) -> Void) async throws -> [String: Any] {
        var failures = 0
        while true {
            try await Task.sleep(for: .seconds(2))
            let status: [String: Any]
            do {
                let (data, resp) = try await send(try request("/api/jobs/\(jobID)"))
                try check(resp, data)
                status = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                failures = 0
            } catch GatewayError.unreachable {
                // Wi-Fi blipped or the app just came back: keep trying for a while.
                failures += 1
                guard failures < 60 else { throw GatewayError.unreachable("lost contact with the PC") }
                await progress(.reconnecting)
                continue
            }

            switch status["status"] as? String {
            case "queued":
                await progress(.queued(ahead: status["position"] as? Int ?? 0))
            case "running":
                await progress(.running(elapsed: status["elapsed"] as? Double ?? 0))
            case "done":
                return status
            case "error":
                throw GatewayError.server(status["error"] as? String ?? "The job failed on the PC.")
            default:
                throw GatewayError.server("Unexpected reply from the PC.")
            }
        }
    }

    // MARK: video

    /// Starts a video job on the PC and returns its id. The job keeps running
    /// on the PC even if the app is closed.
    /// `savePrompt`: the PC also keeps the typed prompt in the hidden album's Prompts list.
    func submitVideo(_ source: VideoSource, prompt: String, quality: Quality,
                     savePrompt: Bool = false) async throws -> String {
        var body: [String: Any] = ["kind": "video", "prompt": prompt, "quality": quality.rawValue,
                                   "save_prompt": savePrompt]
        var r = try request("/api/jobs")
        switch source {
        case .image(let data): body["image"] = data.base64EncodedString()
        case .extendJob(let id): body["extend_job"] = id
        case .extendAlbum(let name, let key):
            body["extend"] = name
            r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        }
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await send(r)
        if case .extendAlbum = source { try checkGallery(resp, data) } else { try check(resp, data) }
        return try jobID(from: data)
    }

    /// Asks the PC to stop a video job (running or waiting). The job then ends
    /// with the error "Video stopped." within a few seconds.
    func cancelJob(_ jobID: String) async throws {
        var r = try request("/api/jobs/\(Self.safe(jobID))/cancel")
        r.httpMethod = "POST"
        let (data, resp) = try await send(r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return }   // already gone
        try check(resp, data)
    }

    /// Waits for a video job, then downloads the MP4 to a temporary file.
    func waitVideo(_ jobID: String, progress: @escaping @MainActor (JobProgress) -> Void) async throws -> VideoResult {
        let status = try await waitForJob(jobID, progress: progress)
        await progress(.downloading)
        let file = try await downloadFile("/api/jobs/\(jobID)/video", galleryKey: nil)
        return VideoResult(fileURL: file, jobID: jobID,
                           seconds: status["seconds"] as? Double ?? 5,
                           parts: status["parts"] as? Int ?? 1,
                           canExtend: status["can_extend"] as? Bool ?? false)
    }

    func videoList(key: String) async throws -> [VideoItem] {
        var r = try request("/api/videos")
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        let obj = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (obj["videos"] as? [[String: Any]] ?? []).compactMap { d in
            guard let name = d["name"] as? String else { return nil }
            let created = Date(timeIntervalSince1970: d["created"] as? Double ?? Double(d["created"] as? Int ?? 0))
            return VideoItem(name: name, created: created,
                             seconds: d["seconds"] as? Double ?? 5, parts: d["parts"] as? Int ?? 1)
        }
    }

    func videoThumb(_ item: VideoItem, key: String) async throws -> UIImage {
        var r = try request("/api/videos/\(Self.safe(item.name))/thumb")
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        guard let img = UIImage(data: data) else { throw GatewayError.badImage }
        return img
    }

    func videoFile(_ item: VideoItem, key: String) async throws -> URL {
        try await downloadFile("/api/videos/\(Self.safe(item.name))", galleryKey: key)
    }

    /// Permanently deletes one video from the PC.
    func deleteVideo(_ item: VideoItem, key: String) async throws {
        var r = try request("/api/videos/\(Self.safe(item.name))")
        r.httpMethod = "DELETE"
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return }  // already gone
        try checkGallery(resp, data)
    }

    /// Downloads to a file in the app's temporary folder (encrypted while the
    /// phone is locked). Callers delete it when it's no longer shown.
    private func downloadFile(_ path: String, galleryKey: String?) async throws -> URL {
        var attempts = 0
        while true {
            do {
                var r = try request(path)
                if let galleryKey { r.setValue(galleryKey, forHTTPHeaderField: "X-Gallery-Key") }
                let (data, resp) = try await send(r)
                if galleryKey != nil { try checkGallery(resp, data) } else { try check(resp, data) }
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("video-\(UUID().uuidString).mp4")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                return url
            } catch GatewayError.unreachable where attempts < 20 {
                attempts += 1
                try await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func safe(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(["_", "."])) ?? ""
    }

    private func jobID(from data: Data) throws -> String {
        guard let id = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String,
              !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        else { throw GatewayError.server("Unexpected reply from the PC.") }
        return id
    }

    private func submit(image: Data, refs: [Data], prompt: String, quality: Quality,
                        savePrompt: Bool) async throws -> String {
        struct Body: Encodable {
            let prompt: String; let image: String; let refs: [String]; let quality: String
            let save_prompt: Bool
        }
        var r = try request("/api/jobs")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Body(prompt: prompt,
                                                   image: image.base64EncodedString(),
                                                   refs: refs.map { $0.base64EncodedString() },
                                                   quality: quality.rawValue,
                                                   save_prompt: savePrompt))
        let (data, resp) = try await send(r)
        try check(resp, data)
        return try jobID(from: data)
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

    /// Changes the word after the date. Needs the current full password,
    /// checked on the PC (wrong ones count toward its lockout).
    func changeGalleryWord(password: String, word: String) async throws -> UnlockResult {
        var r = try request("/api/gallery/word")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["password": password, "word": word])
        let (data, resp) = try await send(r)
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if (resp as? HTTPURLResponse)?.statusCode == 403 {
            let wait = obj["retry_after"] as? Int ?? 0
            return wait > 0 ? .lockedOut(seconds: wait) : .wrongPassword
        }
        try check(resp, data)
        return .unlocked(key: "")
    }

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
        var r = try request("/api/gallery/\(Self.safe(item.name))" + (thumbnail ? "/thumb" : ""))
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
        guard let img = UIImage(data: data) else { throw GatewayError.badImage }
        return img
    }

    /// Delete All: permanently deletes every photo, video and kept text on the PC.
    /// The PC refuses while a job is running.
    func deleteAll(key: String) async throws {
        var r = try request("/api/all")
        r.httpMethod = "DELETE"
        r.setValue(key, forHTTPHeaderField: "X-Gallery-Key")
        let (data, resp) = try await send(r)
        try checkGallery(resp, data)
    }

    /// Permanently deletes one edited photo from the PC.
    func deleteGalleryImage(_ item: GalleryItem, key: String) async throws {
        var r = try request("/api/gallery/\(Self.safe(item.name))")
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
        case 503:
            // e.g. "video models aren't installed"; otherwise the PC is busy.
            if let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String {
                throw GatewayError.server(msg)
            }
            throw GatewayError.busy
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
