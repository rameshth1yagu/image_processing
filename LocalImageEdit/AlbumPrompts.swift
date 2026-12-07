import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The hidden album's Prompts list: every text written in the Prompt tab, and
/// every prompt typed in the Image or Video tab with "Save prompt" ticked,
/// newest first. Tap one to expand it into a scrollable box with Copy,
/// Generate (the local text model writes a new prompt from this one), Use for
/// image / video and Delete.
struct PromptList: View {
    let client: GatewayClient
    let key: String
    @Binding var texts: [TextItem]
    let onLocked: () -> Void
    let onUseForImage: (String) -> Void
    let onUseForVideo: (String) -> Void

    /// The model Generate uses: the one picked in the Prompt tab.
    @AppStorage("textModel") private var model = "hermes"
    @State private var expanded: String?
    /// The item Generate is working on (one at a time).
    @State private var generating: String?
    @State private var generateStarted = Date()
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
                // A new prompt from this one, written by the PC's local text model.
                Button { generate(item) } label: {
                    HStack(spacing: 6) {
                        if generating == item.id {
                            ProgressView().tint(.white)
                            Text("Writing on PC…").bold()
                        } else {
                            Image(systemName: "sparkles")
                            Text("Generate").bold()
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(generating != nil)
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
                if generating == item.id {
                    TimelineView(.periodic(from: generateStarted, by: 1)) { ctx in
                        Text("\(Int(ctx.date.timeIntervalSince(generateStarted))) s · writing a new \(item.kind.label.lowercased()) from this one on your PC. It will appear at the top.")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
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

    /// Asks the PC's local text model for a new prompt based on this one. The
    /// result is kept on the PC like any other and shown at the top, opened.
    private func generate(_ item: TextItem) {
        let words = item.isTyped || item.words <= 0 ? (item.kind == .text ? 120 : 80) : item.words
        generating = item.id
        generateStarted = Date()
        error = nil
        Task {
            defer { generating = nil }
            do {
                _ = try await client.writeText(item.text, kind: item.kind, words: words, model: model) { _ in }
                let fresh = try await client.textList(key: key)
                withAnimation {
                    texts = fresh
                    expanded = fresh.first?.id
                }
            } catch GatewayError.galleryLocked {
                onLocked()
            } catch {
                self.error = error.localizedDescription
            }
        }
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

/// "Save prompt" tick box under the prompt field in the Image and Video tabs.
/// On by default; the choice is remembered and shared by both tabs.
struct SavePromptBox: View {
    static let key = "savePrompt"
    @Binding var on: Bool

    var body: some View {
        Button { on.toggle() } label: {
            Label {
                Text("Save prompt to the hidden Prompts list")
            } icon: {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Color.accentColor : .secondary)
            }
            .font(.subheadline)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
