import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The hidden album's Prompts list: every text written in the Prompt tab,
/// newest first. Tap one to expand it into a scrollable box with Copy, Use
/// for image / video and Delete.
struct PromptList: View {
    let client: GatewayClient
    let key: String
    @Binding var texts: [TextItem]
    let onLocked: () -> Void
    let onUseForImage: (String) -> Void
    let onUseForVideo: (String) -> Void

    @State private var expanded: String?
    @State private var copied: String?
    @State private var toDelete: TextItem?
    @State private var error: String?

    var body: some View {
        LazyVStack(spacing: 8) {
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            ForEach(texts) { item in
                row(item)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .confirmationDialog("Delete this text from the PC?",
                            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete permanently", role: .destructive) {
                if let item = toDelete { Task { await delete(item) } }
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    private func row(_ item: TextItem) -> some View {
        let open = expanded == item.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded = open ? nil : item.id }
            } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.topic.isEmpty ? "(no words)" : item.topic)
                            .font(.headline).lineLimit(open ? nil : 1)
                        Text("\(item.kind.label) · \(item.modelName) · \(item.created.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                        if !open {
                            Text(item.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                // Long texts scroll inside the box.
                ScrollView {
                    Text(item.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 320)
                .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Button { copy(item) } label: {
                        Label(copied == item.id ? "Copied" : "Copy",
                              systemImage: copied == item.id ? "checkmark" : "doc.on.doc")
                    }
                    Spacer()
                    Menu {
                        Button { onUseForImage(item.text) } label: { Label("Use for image", systemImage: "photo") }
                        Button { onUseForVideo(item.text) } label: { Label("Use for video", systemImage: "film") }
                    } label: {
                        Label("Use", systemImage: "arrowshape.turn.up.right")
                    }
                    Button(role: .destructive) { toDelete = item } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete")
                }
                .buttonStyle(.bordered)
                .labelStyle(.titleAndIcon)
                .font(.callout)
                Text("\(item.text.split(whereSeparator: \.isWhitespace).count) words")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func copy(_ item: TextItem) {
        // This phone only: not shared to other devices through Universal Clipboard.
        UIPasteboard.general.setItems([[UTType.plainText.identifier: item.text]], options: [.localOnly: true])
        copied = item.id
    }

    private func delete(_ item: TextItem) async {
        do {
            try await client.deleteText(item, key: key)
            texts.removeAll { $0.id == item.id }
            if expanded == item.id { expanded = nil }
        } catch GatewayError.galleryLocked {
            onLocked()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
