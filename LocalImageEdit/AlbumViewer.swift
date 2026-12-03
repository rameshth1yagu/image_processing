import AVFoundation
import SwiftUI
import UIKit

/// Full-screen viewer for the hidden album. Swipe left or right for the next or
/// previous item; pinch or double-tap to zoom photos and videos.
struct AlbumViewer: View {
    let client: GatewayClient
    let key: String
    let maxParts: Int
    let onLocked: () -> Void
    let onEditPhoto: (UIImage) -> Void
    let onMakeVideo: (UIImage) -> Void
    let onExtendVideo: (VideoItem, URL) -> Void
    let onDeleted: (AlbumEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [AlbumEntry]
    @State private var current: String
    /// Full-size photos and downloaded video files, by entry id.
    @State private var images: [String: UIImage] = [:]
    @State private var videos: [String: URL] = [:]
    /// A video file handed to the Video tab; it must not be deleted here.
    @State private var handedOff: String?
    @State private var note: String?
    @State private var confirmDelete = false

    init(client: GatewayClient, key: String, maxParts: Int, items: [AlbumEntry], start: String,
         onLocked: @escaping () -> Void,
         onEditPhoto: @escaping (UIImage) -> Void,
         onMakeVideo: @escaping (UIImage) -> Void,
         onExtendVideo: @escaping (VideoItem, URL) -> Void,
         onDeleted: @escaping (AlbumEntry) -> Void) {
        self.client = client
        self.key = key
        self.maxParts = maxParts
        self.onLocked = onLocked
        self.onEditPhoto = onEditPhoto
        self.onMakeVideo = onMakeVideo
        self.onExtendVideo = onExtendVideo
        self.onDeleted = onDeleted
        _items = State(initialValue: items)
        _current = State(initialValue: start)
    }

    private var currentEntry: AlbumEntry? { items.first { $0.id == current } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $current) {
                ForEach(items) { entry in
                    page(entry).tag(entry.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
        }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) { bottomBar }
        .onChange(of: current) { _, _ in note = nil }
        .confirmationDialog(currentEntry?.isPhoto == false ? "Delete this video from the PC?" : "Delete this photo from the PC?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete permanently", role: .destructive) { Task { await delete() } }
        } message: {
            Text("This can't be undone.")
        }
        .onDisappear {
            for (id, url) in videos where id != handedOff { TempFiles.remove(url) }
        }
    }

    @ViewBuilder private func page(_ entry: AlbumEntry) -> some View {
        let id = entry.id
        switch entry {
        case .photo(let item):
            PhotoPage(client: client, key: key, item: item, onLocked: locked,
                      image: Binding(get: { images[id] }, set: { images[id] = $0 }))
        case .video(let item):
            VideoPage(client: client, key: key, item: item, isCurrent: current == id, onLocked: locked,
                      file: Binding(get: { videos[id] }, set: { videos[id] = $0 }))
        }
    }

    // MARK: bars

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            Spacer()
            if let entry = currentEntry, let i = items.firstIndex(of: entry) {
                VStack(spacing: 2) {
                    Text("\(i + 1) of \(items.count)").font(.subheadline.bold())
                    Text(entry.created.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                }
            }
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.top, 4)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let note {
                Text(note).font(.caption).foregroundStyle(.white.opacity(0.85)).multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                switch currentEntry {
                case .some(.photo):
                    Button { if let img = images[current] { onEditPhoto(img) } } label: {
                        Label("Edit photo", systemImage: "wand.and.stars")
                    }
                    .disabled(images[current] == nil)
                    Button { if let img = images[current] { onMakeVideo(img) } } label: {
                        Label("Make video", systemImage: "film")
                    }
                    .disabled(images[current] == nil)
                case .some(.video(let item)):
                    Button { extend(item) } label: {
                        Label(item.parts >= maxParts ? "\(maxParts * 5) s maximum" : "Extend +5 s",
                              systemImage: "plus.circle")
                    }
                    .disabled(videos[current] == nil || item.parts >= maxParts)
                case .none:
                    EmptyView()
                }
                Spacer(minLength: 0)
                Button(action: save) { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel("Save to Photos")
                    .disabled(images[current] == nil && videos[current] == nil)
                Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Delete")
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .labelStyle(.titleAndIcon)
        }
        .padding()
        .background(.black.opacity(0.45))
    }

    // MARK: actions

    private func locked() {
        dismiss()
        onLocked()
    }

    private func extend(_ item: VideoItem) {
        guard let url = videos[current] else { return }
        handedOff = current        // the Video tab now owns this file
        onExtendVideo(item, url)
    }

    private func save() {
        switch currentEntry {
        case .some(.photo):
            guard let img = images[current] else { return }
            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
            note = "Saved. If iCloud Photos is on, Apple will sync it like any other photo."
        case .some(.video):
            guard let url = videos[current], UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) else { return }
            UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
            note = "Saved. If iCloud Photos is on, Apple will sync it like any other video."
        case .none:
            break
        }
    }

    private func delete() async {
        guard let entry = currentEntry, let i = items.firstIndex(of: entry) else { return }
        do {
            switch entry {
            case .photo(let item): try await client.deleteGalleryImage(item, key: key)
            case .video(let item): try await client.deleteVideo(item, key: key)
            }
        } catch GatewayError.galleryLocked {
            locked()
            return
        } catch {
            note = error.localizedDescription
            return
        }
        onDeleted(entry)
        TempFiles.remove(videos.removeValue(forKey: entry.id))
        images[entry.id] = nil
        items.remove(at: i)
        if items.isEmpty {
            dismiss()
        } else {
            current = items[min(i, items.count - 1)].id   // show the next item
        }
    }
}

// MARK: pages

private struct PhotoPage: View {
    let client: GatewayClient
    let key: String
    let item: GalleryItem
    let onLocked: () -> Void
    @Binding var image: UIImage?
    @State private var failed: String?

    var body: some View {
        ZStack {
            if let image {
                ZoomableImage(image: image)
            } else if let failed {
                Text(failed).foregroundStyle(.white).padding()
            } else {
                ProgressView().tint(.white)
            }
        }
        .task {
            guard image == nil else { return }
            do {
                image = try await client.galleryImage(item, key: key, thumbnail: false)
            } catch GatewayError.galleryLocked {
                onLocked()
            } catch {
                failed = error.localizedDescription
            }
        }
    }
}

/// Downloads its video only when it becomes the current page, loops it muted,
/// and pauses when swiped away.
private struct VideoPage: View {
    let client: GatewayClient
    let key: String
    let item: VideoItem
    let isCurrent: Bool
    let onLocked: () -> Void
    @Binding var file: URL?
    @State private var player = AVQueuePlayer()
    @State private var looper: AVPlayerLooper?
    @State private var paused = false
    @State private var failed: String?

    var body: some View {
        ZStack {
            if file != nil {
                ZoomablePlayer(player: player)
                    .overlay(alignment: .bottomTrailing) {
                        Button {
                            paused.toggle()
                            apply()
                        } label: {
                            Image(systemName: paused ? "play.fill" : "pause.fill")
                                .font(.headline).foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .padding(.trailing, 16)
                        .padding(.bottom, 90)
                    }
            } else if let failed {
                Text(failed).foregroundStyle(.white).padding()
            } else {
                ProgressView("Loading video…").tint(.white).foregroundStyle(.white)
            }
        }
        .task(id: isCurrent) {
            if isCurrent && file == nil {
                do {
                    file = try await client.videoFile(item, key: key)
                } catch GatewayError.galleryLocked {
                    onLocked()
                } catch {
                    failed = error.localizedDescription
                }
            }
            apply()
        }
        .onChange(of: file) { _, _ in startLoop() }
        .onAppear(perform: startLoop)
        .onDisappear { player.pause() }
    }

    private func startLoop() {
        guard let file, looper == nil else { return }
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
        apply()
    }

    private func apply() {
        if isCurrent && !paused { player.play() } else { player.pause() }
    }
}

// MARK: zooming

/// Pinch to zoom (up to 5x), double-tap to zoom in or back out, drag to pan
/// while zoomed. At normal size it doesn't scroll, so the page swipe works.
final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let content: UIView

    init(content: UIView) {
        self.content = content
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .clear
        addSubview(content)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1 {
            content.frame = bounds
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        if zoomScale > 1 {
            setZoomScale(1, animated: true)
        } else {
            let p = g.location(in: content)
            let w = bounds.width / 2.5, h = bounds.height / 2.5
            zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}

struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        return ZoomScrollView(content: view)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        (view.content as? UIImageView)?.image = image
    }
}

struct ZoomablePlayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> ZoomScrollView {
        let view = PlayerLayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return ZoomScrollView(content: view)
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        (view.content as? PlayerLayerView)?.playerLayer.player = player
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
