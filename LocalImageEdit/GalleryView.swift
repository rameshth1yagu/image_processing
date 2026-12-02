import SwiftUI
import UIKit

/// Hidden screen: opened by tapping a screen's title 5 times.
/// Shows only a password box. The PC checks the password (today's date on
/// the PC, YYYYDDMM) and, if it matches, shows `content`: the album of edited
/// photos or of videos stored on the PC. `relock` returns to the password box.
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
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .multilineTextAlignment(.center)
                    .font(.title2.monospaced())
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 48)
                    .focused($focused)
                    .disabled(checking)
                    .onChange(of: password) { _, new in
                        if new.count >= 8 { submit() }
                    }
                    .onSubmit(submit)
                Spacer()
                Spacer()
            }
            .onAppear { focused = true }
        }
    }

    private func submit() {
        let attempt = String(password.prefix(8))
        guard !checking, attempt.count == 8 else { return }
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

struct GalleryView: View {
    let client: GatewayClient
    let key: String
    let onEdit: (UIImage) -> Void
    let onLocked: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [GalleryItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selected: GalleryItem?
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
                    Text("No edited photos on the PC yet.").foregroundStyle(.secondary).padding(40)
                } else {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(items) { item in
                            Button { tapped(item) } label: {
                                GalleryThumb(client: client, key: key, item: item, onLocked: onLocked)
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
            .navigationTitle(selecting ? "\(picked.count) selected" : "Edited on PC (\(items.count))")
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
            .confirmationDialog("Delete \(picked.count) photo\(picked.count == 1 ? "" : "s") from the PC?",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { Task { await deletePicked() } }
            } message: {
                Text("This can't be undone.")
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $selected) { item in
                GalleryDetail(client: client, key: key, item: item, onLocked: onLocked,
                              onEdit: { image in
                                  selected = nil
                                  onEdit(image)
                                  dismiss()
                              },
                              onDeleted: { items.removeAll { $0.name == item.name } })
            }
        }
    }

    private func tapped(_ item: GalleryItem) {
        if selecting {
            if picked.contains(item.name) { picked.remove(item.name) } else { picked.insert(item.name) }
        } else {
            selected = item
        }
    }

    private func load() async {
        do {
            items = try await client.galleryList(key: key)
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
                try await client.deleteGalleryImage(item, key: key)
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

private struct GalleryThumb: View {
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

private struct GalleryDetail: View {
    let client: GatewayClient
    let key: String
    let item: GalleryItem
    let onLocked: () -> Void
    let onEdit: (UIImage) -> Void
    let onDeleted: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var note: String?
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
                Text(item.created.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote).foregroundStyle(.secondary)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .padding()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if let image { onEdit(image) }
                    } label: {
                        Label("Edit", systemImage: "wand.and.stars")
                    }
                    .disabled(image == nil)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        if let image {
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            note = "Saved. If iCloud Photos is on, Apple will sync it like any other photo."
                        }
                    } label: {
                        Label("Save to Photos", systemImage: "square.and.arrow.down")
                    }
                    .disabled(image == nil)
                    Spacer()
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog("Delete this photo from the PC?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete permanently", role: .destructive) { Task { await delete() } }
            } message: {
                Text("This can't be undone.")
            }
            .task {
                do {
                    image = try await client.galleryImage(item, key: key, thumbnail: false)
                } catch GatewayError.galleryLocked {
                    dismiss()
                    onLocked()
                } catch {
                    note = error.localizedDescription
                }
            }
        }
    }

    private func delete() async {
        do {
            try await client.deleteGalleryImage(item, key: key)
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
