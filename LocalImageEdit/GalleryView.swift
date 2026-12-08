import SwiftUI
import UIKit

/// Hidden screen: opened by tapping a screen's title 5 times.
/// Shows only a password box. The PC checks the password (today's date on
/// the PC, YYYYDDMM, followed by a word set in Settings) and, if it matches, shows `content`: the hidden album of
/// photos and videos stored on the PC. `relock` returns to the password box.
struct GalleryLockView<Content: View>: View {
    let client: GatewayClient
    let content: (_ key: String, _ relock: @escaping () -> Void) -> Content
    @State private var password = ""
    @State private var key: String?
    @State private var checking = false
    @FocusState private var focused: Bool

    init(client: GatewayClient,
         @ViewBuilder content: @escaping (_ key: String, _ relock: @escaping () -> Void) -> Content) {
        self.client = client
        self.content = content
    }

    var body: some View {
        if let key {
            content(key) { self.key = nil }
        } else {
            VStack {
                Spacer()
                SecureField("", text: $password)
                    .keyboardType(.asciiCapable)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .multilineTextAlignment(.center)
                    .font(.title2.monospaced())
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 48)
                    .focused($focused)
                    .disabled(checking)
                    .onSubmit(submit)
                Spacer()
                Spacer()
            }
            .onAppear { focused = true }
        }
    }

    private func submit() {
        let attempt = String(password.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        guard !checking, attempt.count > 8 else { return }
        checking = true
        Task {
            defer { checking = false }
            let result = try? await client.unlockGallery(password: attempt)
            if case .unlocked(let k)? = result {
                key = k
            } else {
                password = ""
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                focused = true
            }
        }
    }
}

/// One photo or video stored on the PC.
enum AlbumEntry: Identifiable, Hashable {
    case photo(GalleryItem)
    case video(VideoItem)

    var id: String {
        switch self {
        case .photo(let p): return "p:" + p.name
        case .video(let v): return "v:" + v.name
        }
    }

    var created: Date {
        switch self {
        case .photo(let p): return p.created
        case .video(let v): return v.created
        }
    }

    var isPhoto: Bool {
        if case .photo = self { return true }
        return false
    }
}

/// The hidden album: every edited photo, video and written prompt stored on
/// the PC, newest first. Opened from any tab (5 taps on its title + date password).
struct AlbumView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", photos = "Photos", videos = "Videos", prompts = "Prompts"
        var id: String { rawValue }
    }

    let client: GatewayClient
    let key: String
    let maxParts: Int
    let onLocked: () -> Void
    let onUnpair: () -> Void
    /// Photo → Image tab, to edit further.
    let onEditPhoto: (UIImage) -> Void
    /// Photo → Video tab, to turn into a video.
    let onMakeVideo: (UIImage) -> Void
    /// Video (and its downloaded file) → Video tab, to extend.
    let onExtendVideo: (VideoItem, URL) -> Void
    /// A kept text → that tab's prompt box.
    let onPromptForImage: (String) -> Void
    let onPromptForVideo: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all
    @State private var entries: [AlbumEntry] = []
    @State private var texts: [TextItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selected: AlbumEntry?
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var confirmDelete = false
    @State private var confirmDeleteAll = false
    @State private var showSettings = false
    @State private var deleting = false

    private let columns = [GridItem(.adaptive(minimum: 105), spacing: 4)]

    private var shown: [AlbumEntry] {
        switch filter {
        case .all: return entries
        case .photos: return entries.filter(\.isPhoto)
        case .videos: return entries.filter { !$0.isPhoto }
        case .prompts: return []
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 8)

                if let error {
                    Text(error).foregroundStyle(.red).padding()
                } else if loading {
                    ProgressView().padding(40)
                } else if filter == .prompts {
                    if texts.isEmpty {
                        Text("No prompts yet. Texts written in the Prompt tab appear here.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40)
                    } else {
                        PromptList(client: client, key: key, texts: $texts, onLocked: onLocked,
                                   onUseForImage: onPromptForImage, onUseForVideo: onPromptForVideo)
                    }
                } else if shown.isEmpty {
                    Text(filter == .videos ? "No videos on the PC yet."
                         : filter == .photos ? "No edited photos on the PC yet." : "Nothing on the PC yet.")
                        .foregroundStyle(.secondary).padding(40)
                } else {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(shown) { entry in
                            Button { tapped(entry) } label: {
                                thumb(entry)
                                    .overlay(alignment: .bottomTrailing) {
                                        if selecting {
                                            Image(systemName: picked.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(.white, picked.contains(entry.id) ? Color.accentColor : .black.opacity(0.3))
                                                .padding(6)
                                        }
                                    }
                                    .opacity(selecting && !picked.contains(entry.id) ? 0.75 : 1)
                            }
                        }
                    }
                    .padding(4)
                }
            }
            .navigationTitle(selecting ? "\(picked.count) selected"
                             : "On PC (\(filter == .prompts ? texts.count : shown.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !entries.isEmpty && filter != .prompts {
                        Button(selecting ? "Cancel" : "Select") {
                            selecting.toggle()
                            picked = []
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !selecting {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    if selecting {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete \(picked.count)", systemImage: "trash")
                        }
                        .disabled(picked.isEmpty || deleting)
                    } else if !entries.isEmpty || !texts.isEmpty {
                        Button(role: .destructive) { confirmDeleteAll = true } label: {
                            if deleting {
                                ProgressView()
                            } else {
                                Label("Delete All", systemImage: "trash")
                                    .labelStyle(.titleAndIcon)
                            }
                        }
                        .tint(.red)
                        .disabled(deleting)
                    }
                }
            }
            .confirmationDialog("Delete \(picked.count) item\(picked.count == 1 ? "" : "s") from the PC?",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { Task { await deletePicked() } }
            } message: {
                Text("This can't be undone.")
            }
            .confirmationDialog("Delete everything on the PC?",
                                isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete all \(entries.count + texts.count) permanently", role: .destructive) {
                    Task { await deleteAll() }
                }
            } message: {
                Text("Every photo, video and prompt (\(photoCount) photos, \(entries.count - photoCount) videos, \(texts.count) prompts) will be deleted from the PC. This can't be undone.")
            }
            .sheet(isPresented: $showSettings) {
                // Settings live only here.
                SettingsView(client: client, onUnpair: onUnpair)
            }
            .refreshable { await load() }
            .task { await load() }
            .onChange(of: filter) { _, f in
                if f == .prompts { selecting = false; picked = [] }   // prompts are deleted one by one
            }
            .fullScreenCover(item: $selected) { entry in
                // Swipe through what the filter shows, starting at the tapped item.
                // Picking an action closes the whole album (MainView), so no extra dismiss here.
                AlbumViewer(client: client, key: key, maxParts: maxParts, items: shown, start: entry.id,
                            onLocked: onLocked, onEditPhoto: onEditPhoto, onMakeVideo: onMakeVideo,
                            onExtendVideo: onExtendVideo,
                            onDeleted: { gone in entries.removeAll { $0.id == gone.id } })
            }
        }
    }

    @ViewBuilder private func thumb(_ entry: AlbumEntry) -> some View {
        switch entry {
        case .photo(let item): PhotoThumb(client: client, key: key, item: item, onLocked: onLocked)
        case .video(let item): VideoThumb(client: client, key: key, item: item, onLocked: onLocked)
        }
    }

    private func tapped(_ entry: AlbumEntry) {
        if selecting {
            if picked.contains(entry.id) { picked.remove(entry.id) } else { picked.insert(entry.id) }
        } else {
            selected = entry
        }
    }

    private func load() async {
        do {
            let photos = try await client.galleryList(key: key).map(AlbumEntry.photo)
            var videos: [AlbumEntry] = []
            do {
                videos = try await client.videoList(key: key).map(AlbumEntry.video)
            } catch GatewayError.galleryLocked {
                throw GatewayError.galleryLocked
            } catch {
                videos = []   // PC without the video feature: show photos only
            }
            entries = (photos + videos).sorted { $0.created > $1.created }
            do {
                texts = try await client.textList(key: key)
            } catch GatewayError.galleryLocked {
                throw GatewayError.galleryLocked
            } catch {
                texts = []    // PC without the text feature
            }
            error = nil
        } catch GatewayError.galleryLocked {
            onLocked()
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private var photoCount: Int { entries.filter(\.isPhoto).count }

    private func deleteAll() async {
        deleting = true
        defer { deleting = false }
        do {
            try await client.deleteAll(key: key)
            entries = []
            texts = []
            error = nil
        } catch GatewayError.galleryLocked {
            onLocked()
        } catch {
            self.error = error.localizedDescription
            await load()      // show what's left
        }
    }

    private func deletePicked() async {
        deleting = true
        defer { deleting = false }
        for entry in entries where picked.contains(entry.id) {
            do {
                switch entry {
                case .photo(let item): try await client.deleteGalleryImage(item, key: key)
                case .video(let item): try await client.deleteVideo(item, key: key)
                }
                entries.removeAll { $0.id == entry.id }
                picked.remove(entry.id)
            } catch GatewayError.galleryLocked {
                onLocked()
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        selecting = false
    }
}

struct PhotoThumb: View {
    let client: GatewayClient
    let key: String
    let item: GalleryItem
    let onLocked: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .task {
                do {
                    image = try await client.galleryImage(item, key: key, thumbnail: true)
                } catch GatewayError.galleryLocked {
                    onLocked()
                } catch {}
            }
    }
}
