import SwiftUI
import UIKit

/// Hidden album of every video stored on the PC. Opened from the Video tab
/// (5 taps on "Local Video", then the same date password as the photo album).
struct VideoGalleryView: View {
    let client: GatewayClient
    let key: String
    let maxParts: Int
    let onLocked: () -> Void
    /// Called with a video the user wants to extend, and its downloaded file.
    let onExtend: (VideoItem, URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [VideoItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selected: VideoItem?
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var confirmDelete = false
    @State private var deleting = false

    private let columns = [GridItem(.adaptive(minimum: 105), spacing: 4)]

    var body: some View {
        NavigationStack {
            ScrollView {
                if let error {
                    Text(error).foregroundStyle(.red).padding()
                } else if loading {
                    ProgressView().padding(40)
                } else if items.isEmpty {
                    Text("No videos on the PC yet.").foregroundStyle(.secondary).padding(40)
                } else {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(items) { item in
                            Button { tapped(item) } label: {
                                VideoThumb(client: client, key: key, item: item, onLocked: onLocked)
                                    .overlay(alignment: .bottomTrailing) {
                                        if selecting {
                                            Image(systemName: picked.contains(item.name) ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(.white, picked.contains(item.name) ? Color.accentColor : .black.opacity(0.3))
                                                .padding(6)
                                        }
                                    }
                                    .opacity(selecting && !picked.contains(item.name) ? 0.75 : 1)
                            }
                        }
                    }
                    .padding(4)
                }
            }
            .navigationTitle(selecting ? "\(picked.count) selected" : "Videos on PC (\(items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !items.isEmpty {
                        Button(selecting ? "Cancel" : "Select") {
                            selecting.toggle()
                            picked = []
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if !selecting { Button("Done") { dismiss() } }
                }
                ToolbarItem(placement: .bottomBar) {
                    if selecting {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete \(picked.count)", systemImage: "trash")
                        }
                        .disabled(picked.isEmpty || deleting)
                    }
                }
            }
            .confirmationDialog("Delete \(picked.count) video\(picked.count == 1 ? "" : "s") from the PC?",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { Task { await deletePicked() } }
            } message: {
                Text("This can't be undone.")
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $selected) { item in
                VideoDetail(client: client, key: key, item: item, maxParts: maxParts, onLocked: onLocked,
                            onExtend: { url in
                                selected = nil
                                onExtend(item, url)
                                dismiss()
                            },
                            onDeleted: { items.removeAll { $0.name == item.name } })
            }
        }
    }

    private func tapped(_ item: VideoItem) {
        if selecting {
            if picked.contains(item.name) { picked.remove(item.name) } else { picked.insert(item.name) }
        } else {
            selected = item
        }
    }

    private func load() async {
        do {
            items = try await client.videoList(key: key)
            error = nil
        } catch GatewayError.galleryLocked {
            onLocked()
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func deletePicked() async {
        deleting = true
        defer { deleting = false }
        for item in items where picked.contains(item.name) {
            do {
                try await client.deleteVideo(item, key: key)
                items.removeAll { $0.name == item.name }
                picked.remove(item.name)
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

private struct VideoThumb: View {
    let client: GatewayClient
    let key: String
    let item: VideoItem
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
            .overlay(alignment: .bottomLeading) {
                Label("\(Int(item.seconds.rounded())) s", systemImage: "play.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.5), in: Capsule())
                    .padding(5)
            }
            .task {
                do {
                    image = try await client.videoThumb(item, key: key)
                } catch GatewayError.galleryLocked {
                    onLocked()
                } catch {}
            }
    }
}

private struct VideoDetail: View {
    let client: GatewayClient
    let key: String
    let item: VideoItem
    let maxParts: Int
    let onLocked: () -> Void
    let onExtend: (URL) -> Void
    let onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var handedOff = false
    @State private var note: String?
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let url {
                    LoopingVideo(url: url)
                } else {
                    ProgressView("Loading video…").frame(maxHeight: .infinity)
                }
                Text("\(Int(item.seconds.rounded())) s · " + item.created.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote).foregroundStyle(.secondary)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .padding()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let url {
                            handedOff = true   // the Video tab now owns the downloaded file
                            onExtend(url)
                        }
                    } label: {
                        Label("Extend +5 s", systemImage: "plus.circle")
                    }
                    .disabled(url == nil || item.parts >= maxParts)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        if let url, UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) {
                            UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
                            note = "Saved. If iCloud Photos is on, Apple will sync it like any other video."
                        }
                    } label: {
                        Label("Save to Photos", systemImage: "square.and.arrow.down")
                    }
                    .disabled(url == nil)
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog("Delete this video from the PC?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { Task { await delete() } }
            } message: {
                Text("This can't be undone.")
            }
            .task {
                do {
                    url = try await client.videoFile(item, key: key)
                } catch GatewayError.galleryLocked {
                    dismiss()
                    onLocked()
                } catch {
                    note = error.localizedDescription
                }
            }
            .onDisappear {
                if !handedOff { TempFiles.remove(url) }
            }
        }
    }

    private func delete() async {
        do {
            try await client.deleteVideo(item, key: key)
            onDeleted()
            dismiss()
        } catch GatewayError.galleryLocked {
            dismiss()
            onLocked()
        } catch {
            note = error.localizedDescription
        }
    }
}
