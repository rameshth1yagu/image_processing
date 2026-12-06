import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A few words → text of about the chosen length, written by the PC's local
/// text model (Qwen3 4B). Plain text, or a prompt to hand to the Image or
/// Video tab. Nothing is stored: the words and the result live only in this
/// screen and in the PC's memory while it writes.
/// Tapping the "Local Prompt" title 5 times opens the hidden album.
struct PromptView: View {
    let client: GatewayClient
    let onUnpair: () -> Void
    let onOpenAlbum: () -> Void
    /// Hands the written prompt to the Image or Video tab.
    let onUseForImage: (String) -> Void
    let onUseForVideo: (String) -> Void

    private static let lengths = [30, 50, 80, 120, 200, 300, 500, 800, 1000]

    @EnvironmentObject private var network: NetworkMonitor
    @State private var topic = ""
    @State private var kind: TextKind = .text
    @State private var words = 120
    @State private var result: String?
    @State private var working = false
    @State private var startedAt = Date()
    @State private var jobProgress: JobProgress = .uploading
    @State private var error: String?
    @State private var note: String?
    @State private var health: HealthInfo?
    @State private var refreshStatus = 0
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 5 taps on the title opens the hidden album (photos and videos).
                    HiddenTitle(text: "Local Prompt", onSecret: onOpenAlbum)
                    ConnectionBar(client: client, refresh: refreshStatus) { health = $0 }
                    if let h = health, h.ok, !h.text {
                        Label("The text model isn't installed on the PC yet.", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    TextField("A few words, e.g. “a lighthouse at dawn in a storm”", text: $topic, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                        .focused($typing)
                    Picker("Write", selection: $kind) {
                        ForEach(TextKind.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: kind) { _, k in
                        if k != .text && words > 120 { words = 80 }   // prompts work best short
                    }
                    HStack {
                        Text("Length")
                        Spacer()
                        Picker("Length", selection: $words) {
                            ForEach(Self.lengths, id: \.self) { Text("About \($0) words").tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                    Button(action: run) {
                        HStack {
                            if working { ProgressView().tint(.white) }
                            Text(working ? progressText : (result == nil ? "Write" : "Write again")).bold()
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canRun)
                    if working {
                        TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                            Text("\(Int(ctx.date.timeIntervalSince(startedAt))) s · written on your PC, nothing leaves your Wi-Fi")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    if let result { resultSection(result) }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Check connection") { refreshStatus += 1 }
                        Button("Unpair this PC", role: .destructive, action: onUnpair)
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private func resultSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            Text("\(wordCount(text)) words").font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button { copy(text) } label: { Label("Copy", systemImage: "doc.on.doc") }
                Spacer()
                Button { onUseForImage(text) } label: { Label("Use for image", systemImage: "photo") }
                Button { onUseForVideo(text) } label: { Label("Use for video", systemImage: "film") }
            }
            .buttonStyle(.bordered)
            .labelStyle(.titleAndIcon)
            .font(.callout)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    // MARK: actions

    private var canRun: Bool {
        !working && network.blockReason == nil && health?.text != false
            && !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func run() {
        if let why = network.blockReason { error = why; return }  // re-check right before sending
        let words = self.words, kind = self.kind
        let text = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        typing = false
        working = true
        error = nil
        note = nil
        startedAt = Date()
        jobProgress = .uploading
        Task {
            defer { working = false }
            do {
                result = try await client.writeText(text, kind: kind, words: words) { p in jobProgress = p }
            } catch {
                self.error = error.localizedDescription
            }
            refreshStatus += 1
        }
    }

    private func copy(_ text: String) {
        // Local only: not shared to other devices through Universal Clipboard.
        UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true])
        note = "Copied (this phone only)."
    }

    private func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    private var progressText: String {
        switch jobProgress {
        case .uploading: return "Sending to PC…"
        case .queued(let ahead): return ahead > 0 ? "Waiting (\(ahead) ahead)…" : "Starting…"
        case .running: return "Writing on PC…"
        case .reconnecting: return "Reconnecting…"
        case .downloading: return "Receiving…"
        }
    }
}
