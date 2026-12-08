import AVKit
import SwiftUI
import UIKit

/// Bottom tabs: Image (edit a photo), Video (photo to video) and Prompt (a few
/// words to text). All share one connection to the paired PC and one hidden
/// album (photos and videos), opened by tapping any tab's title 5 times.
struct MainView: View {
    let onUnpair: () -> Void
    @State private var client: GatewayClient
    @SceneStorage("tab") private var tab = "image"
    @State private var showAlbum = false
    /// Items picked in the album, on their way to a tab.
    @State private var photoForEdit: IncomingPhoto?
    @State private var photoForVideo: IncomingPhoto?
    @State private var videoToExtend: IncomingVideo?
    /// Prompts written in the Prompt tab, on their way to a tab.
    @State private var promptForEdit: String?
    @State private var promptForVideo: String?
    /// How many 5-second parts the PC allows (it says so in its health check).
    @State private var maxParts = 10

    init(pairing: Pairing, onUnpair: @escaping () -> Void) {
        self.onUnpair = onUnpair
        _client = State(initialValue: GatewayClient(pairing: pairing))
    }

    var body: some View {
        TabView(selection: $tab) {
            EditorView(client: client, onUnpair: onUnpair, onOpenAlbum: { showAlbum = true },
                       incoming: $photoForEdit, incomingPrompt: $promptForEdit)
                .tabItem { Label("Image", systemImage: "photo") }
                .tag("image")
            VideoView(client: client, onUnpair: onUnpair, onOpenAlbum: { showAlbum = true },
                      incoming: $photoForVideo, incomingVideo: $videoToExtend,
                      incomingPrompt: $promptForVideo)
                .tabItem { Label("Video", systemImage: "film") }
                .tag("video")
            PromptView(client: client, onUnpair: onUnpair, onOpenAlbum: { showAlbum = true },
                       onUseForImage: { text in
                           promptForEdit = text
                           tab = "image"
                       },
                       onUseForVideo: { text in
                           promptForVideo = text
                           tab = "video"
                       })
                .tabItem { Label("Prompt", systemImage: "text.cursor") }
                .tag("prompt")
        }
        .sheet(isPresented: $showAlbum) {
            GalleryLockView(client: client) { key, relock in
                AlbumView(client: client, key: key, maxParts: maxParts, onLocked: relock,
                          onUnpair: onUnpair,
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
                          },
                          onPromptForImage: { text in
                              promptForEdit = text
                              tab = "image"
                              showAlbum = false
                          },
                          onPromptForVideo: { text in
                              promptForVideo = text
                              tab = "video"
                              showAlbum = false
                          })
            }
        }
        .task {
            TempFiles.removeOldVideos()
            if !["image", "video", "prompt"].contains(tab) { tab = "image" }   // Settings used to be a tab
        }
        .task(id: showAlbum) {
            if showAlbum, let h = try? await client.healthInfo() {
                maxParts = max(1, h.videoMaxSeconds / 5)
            }
        }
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

/// Large screen title. Tapping it 5 times in a row (each tap within 1.5 s of
/// the one before) calls `onSecret`
/// (opens the hidden album's password box). Holding it for 2 seconds locks the
/// app to the Notes screen at once. Nothing hints that it does either.
struct HiddenTitle: View {
    let text: String
    let onSecret: () -> Void
    @State private var taps: [Date] = []

    var body: some View {
        Text(text)
            .font(.largeTitle.bold())
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)   // the whole row takes taps
            .contentShape(Rectangle())
            .onTapGesture {
                let now = Date()
                if let last = taps.last, now.timeIntervalSince(last) > 1.5 { taps = [] }
                taps.append(now)
                if taps.count >= 5 {
                    taps = []
                    onSecret()
                }
            }
            .onLongPressGesture(minimumDuration: 2) {
                taps = []
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                PrivacyCover.shared.show()      // works even if the idle cover is off
            }
            .background(GeometryReader { g in
                let frame = g.frame(in: .global)
                Color.clear
                    .onAppear { PrivacyCover.shared.titleFrames[text] = frame }
                    .onChange(of: frame) { _, f in PrivacyCover.shared.titleFrames[text] = f }
                    .onDisappear { PrivacyCover.shared.titleFrames[text] = nil }
            })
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

/// Plays a local video file on a muted loop. Pinch to zoom;
/// buttons for playback speed and pause.
struct LoopingVideo: View {
    let url: URL
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    @State private var paused = false
    @AppStorage(Playback.speedKey) private var speed = 1.0

    var body: some View {
        ZoomablePlayer(player: player)
            .overlay(alignment: .bottomTrailing) {
                PlaybackButtons(paused: $paused, speed: $speed).padding(10)
            }
            .onAppear(perform: start)
            .onChange(of: url) { _, _ in start() }
            .onChange(of: paused) { _, _ in apply() }
            .onChange(of: speed) { _, _ in apply() }
            .onDisappear { player.pause() }
    }

    private func start() {
        looper?.disableLooping()
        player.removeAllItems()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        apply()
    }

    private func apply() {
        Playback.apply(player, playing: !paused, speed: speed)
    }
}

/// Playback speed, shared by every video player in the app and remembered.
enum Playback {
    static let speedKey = "videoSpeed"
    static let speeds: [Double] = [0.1, 0.25, 0.5, 1, 1.5, 2]

    static func label(_ speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    static func apply(_ player: AVPlayer, playing: Bool, speed: Double) {
        player.defaultRate = Float(speed)    // used by play() and when the loop restarts
        if playing {
            player.rate = Float(speed)
        } else {
            player.pause()
        }
    }
}

/// Speed menu (0.1× to 2×) and play/pause, drawn over a video.
struct PlaybackButtons: View {
    @Binding var paused: Bool
    @Binding var speed: Double

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Speed", selection: $speed) {
                    ForEach(Playback.speeds, id: \.self) { Text(Playback.label($0)).tag($0) }
                }
            } label: {
                Text(Playback.label(speed))
                    .font(.subheadline.bold().monospacedDigit())
                    .frame(minWidth: 52, minHeight: 44)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityLabel("Playback speed")
            Button { paused.toggle() } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel(paused ? "Play" : "Pause")
        }
        .foregroundStyle(.white)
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

/// Closes the keyboard, whichever field has it. It opens again on the next tap
/// into a text field.
enum Keyboard {
    @MainActor static func hide() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
