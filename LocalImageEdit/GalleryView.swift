import SwiftUI
import UIKit

/// Hidden screen: opened by tapping the "Local Edit" title 5 times.
/// Shows only a password box. The PC checks the password (today's date on
/// the PC, YYYYDDMM) and, if it matches, the gallery of every edited photo
/// stored on the PC appears.
struct GalleryLockView: View {
    let client: GatewayClient
    @State private var password = ""
    @State private var key: String?
    @State private var checking = false
    @FocusState private var focused: Bool

    var body: some View {
        if let key {
            GalleryView(client: client, key: key) { self.key = nil }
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
    let onLocked: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var items: [GalleryItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var selected: GalleryItem?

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
                            Button { selected = item } label: {
                                GalleryThumb(client: client, key: key, item: item, onLocked: onLocked)
                            }
                        }
                    }
                    .padding(4)
                }
            }
            .navigationTitle("Edited on PC (\(items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .refreshable { await load() }
            .task { await load() }
            .sheet(item: $selected) { item in
                GalleryDetail(client: client, key: key, item: item, onLocked: onLocked)
            }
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
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var note: String?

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
                    Button("Save to Photos") {
                        if let image {
                            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                            note = "Saved. If iCloud Photos is on, Apple will sync it like any other photo."
                        }
                    }
                    .disabled(image == nil)
                }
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
}
