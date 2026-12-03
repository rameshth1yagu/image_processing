import AVKit
import SwiftUI
import UIKit

/// Bottom tabs: Image (edit a photo) and Video (photo to video). Both share one
/// connection to the paired PC and one hidden album (photos and videos), opened
/// by tapping either tab's title 5 times.
struct MainView: View {
    let onUnpair: () -> Void
    @State private var client: GatewayClient
    @SceneStorage("tab") private var tab = "image"
    @State private var showAlbum = false
    /// Items picked in the album, on their way to a tab.
    @State private var photoForEdit: IncomingPhoto?
    @State private var photoForVideo: IncomingPhoto?
    @State private var videoToExtend: IncomingVideo?

    init(pairing: Pairing, onUnpair: @escaping () -> Void) {
        self.onUnpair = onUnpair
        _client = State(initialValue: GatewayClient(pairing: pairing))
    }

    var body: some View {
        TabView(selection: $tab) {
            EditorView(client: client, onUnpair: onUnpair, onOpenAlbum: { showAlbum = true },
                       incoming: $photoForEdit)
                .tabItem { Label("Image", systemImage: "photo") }
                .tag("image")
            VideoView(client: client, onUnpair: onUnpair, onOpenAlbum: { showAlbum = true },
                      incoming: $photoForVideo, incomingVideo: $videoToExtend)
                .tabItem { Label("Video", systemImage: "film") }
                .tag("video")
        }
        .sheet(isPresented: $showAlbum) {
            GalleryLockView(client: client) { key, relock in
                AlbumView(client: client, key: key, maxParts: 4, onLocked: relock,
                          onEditPhoto: { image in
                              photoForEdit = IncomingPhoto(image: image)
                              tab = "image"
                              showAlbum = false
                          },
                          onMakeVideo: { image in
                              photoForVideo = IncomingPhoto(image: image)
                              tab = "video"
                              showAlbum = false
                          },
                          onExtendVideo: { item, url in
                              videoToExtend = IncomingVideo(item: item, key: key, url: url)
                              tab = "video"
                              showAlbum = false
                          })
            }
        }
        .task { TempFiles.removeOldVideos() }
    }
}

/// A video from the album on its way to the Video tab, to be extended.
struct IncomingVideo: Equatable {
    let id = UUID()
    let item: VideoItem
    let key: String
    let url: URL
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// A photo handed from one tab to another (the id makes each hand-off a change).
struct IncomingPhoto: Equatable {
    let id = UUID()
    let image: UIImage
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Large screen title. Tapping it 5 times within 3 seconds calls `onSecret`
/// (opens the hidden album's password box). Nothing hints that it's tappable.
struct HiddenTitle: View {
    let text: String
    let onSecret: () -> Void
    @State private var taps: [Date] = []

    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .contentShape(Rectangle())
            .onTapGesture {
                let now = Date()
                taps = taps.filter { now.timeIntervalSince($0) < 3 } + [now]
                if taps.count >= 5 {
                    taps = []
                    onSecret()
                }
            }
    }
}

/// Green/red/orange dot showing whether the PC can be reached over local Wi-Fi.
/// Re-checks when Wi-Fi changes or `refresh` changes.
struct ConnectionBar: View {
    let client: GatewayClient
    var refresh = 0
    var onHealth: (HealthInfo?) -> Void = { _ in }
    @EnvironmentObject private var network: NetworkMonitor
    @State private var online: Bool?

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(text).font(.footnote)
            Spacer()
            Text(client.pairing.host).font(.footnote.monospaced()).foregroundStyle(.secondary)
        }
        .task(id: "\(refresh)-\(network.onWiFi)-\(network.vpnActive)") { await ping() }
    }

    private func ping() async {
        guard network.blockReason == nil else { online = nil; onHealth(nil); return }
        let h = try? await client.healthInfo()
        online = h?.ok ?? false
        onHealth(h)
    }

    private var color: Color {
        if network.blockReason != nil { return .orange }
        switch online { case true?: return .green; case false?: return .red; default: return .gray }
    }

    private var text: String {
        if let why = network.blockReason { return why }
        switch online {
        case true?: return "PC connected · local Wi-Fi only"
        case false?: return "PC not reachable"
        default: return "Checking…"
        }
    }
}

/// Plays a local video file on a muted loop.
struct LoopingVideo: View {
    let url: URL
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?

    var body: some View {
        VideoPlayer(player: player)
            .onAppear(perform: start)
            .onChange(of: url) { _, _ in start() }
            .onDisappear { player.pause() }
    }

    private func start() {
        looper?.disableLooping()
        player.removeAllItems()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        player.play()
    }
}

enum TempFiles {
    /// Downloaded videos are temporary copies; clear any left from a previous run.
    static func removeOldVideos() {
        let dir = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix("video-") && f.pathExtension == "mp4" {
            try? FileManager.default.removeItem(at: f)
        }
    }

    static func remove(_ url: URL?) {
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
