import PhotosUI
import SwiftUI
import UIKit

struct EditorView: View {
    let onUnpair: () -> Void
    @State private var client: GatewayClient

    init(pairing: Pairing, onUnpair: @escaping () -> Void) {
        self.onUnpair = onUnpair
        _client = State(initialValue: GatewayClient(pairing: pairing))
    }

    @EnvironmentObject private var network: NetworkMonitor
    @State private var pick: PhotosPickerItem?
    @State private var refPicks: [PhotosPickerItem] = []
    @State private var source: UIImage?
    @State private var refs: [UIImage] = []
    @State private var prompt = ""
    @State private var quality: Quality = .fast
    @State private var result: EditResult?
    @State private var showOriginal = false
    @State private var working = false
    @State private var startedAt = Date()
    @State private var error: String?
    @State private var pcOnline: Bool?
    @State private var savedNote: String?
    @State private var jobProgress: JobProgress = .uploading
    @State private var titleTaps: [Date] = []
    @State private var showGalleryLock = false

    /// 5 taps on the title within 3 seconds opens the hidden gallery password box.
    private func titleTapped() {
        let now = Date()
        titleTaps = titleTaps.filter { now.timeIntervalSince($0) < 3 } + [now]
        if titleTaps.count >= 5 {
            titleTaps = []
            showGalleryLock = true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Local Edit")
                        .font(.largeTitle.bold())
                        .contentShape(Rectangle())
                        .onTapGesture(perform: titleTapped)
                    statusBar
                    imageArea
                    pickers
                    TextField("Describe the edit, e.g. “remove the person on the left”", text: $prompt, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                    Picker("Quality", selection: $quality) {
                        ForEach(Quality.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Button(action: runEdit) {
                        HStack {
                            if working { ProgressView().tint(.white) }
                            Text(working ? progressText : "Edit image").bold()
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canEdit)
                    if working {
                        TimelineView(.periodic(from: startedAt, by: 1)) { ctx in
                            Text("\(Int(ctx.date.timeIntervalSince(startedAt))) s · you can lock the phone or switch apps; the edit keeps running on the PC")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    if result != nil { resultActions }
                }
                .padding()
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showGalleryLock) {
                GalleryLockView(client: client) { image in
                    // A photo picked in the hidden album becomes the image to edit.
                    source = image
                    result = nil
                    error = nil
                    savedNote = nil
                    showGalleryLock = false
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Check connection") { Task { await ping() } }
                        Button("Unpair this PC", role: .destructive, action: onUnpair)
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .task { await ping() }
            .onChange(of: network.onWiFi) { _, _ in Task { await ping() } }
            .onChange(of: pick) { _, item in Task { await loadMain(item) } }
            .onChange(of: refPicks) { _, items in Task { await loadRefs(items) } }
        }
    }

    // MARK: sections

    private var statusBar: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 10, height: 10)
            Text(statusText).font(.footnote)
            Spacer()
            Text(client.pairing.host).font(.footnote.monospaced()).foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        if network.blockReason != nil { return .orange }
        switch pcOnline { case true?: return .green; case false?: return .red; default: return .gray }
    }

    private var statusText: String {
        if let why = network.blockReason { return why }
        switch pcOnline {
        case true?: return "PC connected · local Wi-Fi only"
        case false?: return "PC not reachable"
        default: return "Checking…"
        }
    }

    @ViewBuilder private var imageArea: some View {
        let shown = (showOriginal || result == nil) ? source : result?.image
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground))
            if let shown {
                Image(uiImage: shown).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Label("Choose a photo", systemImage: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .overlay(alignment: .bottomLeading) {
            if result != nil {
                Text(showOriginal ? "Original" : "Edited · hold to compare")
                    .font(.caption).padding(6).background(.ultraThinMaterial, in: Capsule()).padding(8)
            }
        }
        .onLongPressGesture(minimumDuration: 600, perform: {}, onPressingChanged: { showOriginal = $0 && result != nil })
    }

    private var pickers: some View {
        HStack {
            PhotosPicker(selection: $pick, matching: .images) {
                Label(source == nil ? "Photo" : "Change photo", systemImage: "photo.on.rectangle")
            }
            Spacer()
            PhotosPicker(selection: $refPicks, maxSelectionCount: 2, matching: .images) {
                Label(refs.isEmpty ? "Reference (optional)" : "\(refs.count) reference", systemImage: "square.on.square")
            }
        }
        .buttonStyle(.bordered)
    }

    private var resultActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let r = result {
                Text("Done in \(r.seconds) s · seed \(r.seed)").font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button("Edit again from this") {
                    source = result?.image
                    result = nil
                }
                Spacer()
                Button("Save to Photos") {
                    if let img = result?.image {
                        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                        savedNote = "Saved. If iCloud Photos is on, Apple will sync it like any other photo."
                    }
                }
            }
            .buttonStyle(.bordered)
            if let savedNote { Text(savedNote).font(.caption).foregroundStyle(.secondary) }
        }
    }

    // MARK: actions

    private var canEdit: Bool {
        !working && source != nil && network.blockReason == nil
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func ping() async {
        guard network.blockReason == nil else { pcOnline = nil; return }
        pcOnline = (try? await client.health()) ?? false
    }

    private func loadMain(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data) else { return }
        source = img
        result = nil
        savedNote = nil
    }

    private func loadRefs(_ items: [PhotosPickerItem]) async {
        var out: [UIImage] = []
        for item in items {
            if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { out.append(img) }
        }
        refs = out
    }

    private func runEdit() {
        if let why = network.blockReason { error = why; return }  // re-check right before sending
        guard let source, let main = ImagePrep.jpeg(source) else { error = "Couldn't read the image."; return }
        let refData = refs.compactMap { ImagePrep.jpeg($0, maxSide: 1024) }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        working = true
        error = nil
        savedNote = nil
        startedAt = Date()
        jobProgress = .uploading
        // Ask iOS for extra time so the upload can finish if the app goes to the background.
        let bg = BackgroundTask()
        bg.begin("upload-edit")
        Task {
            defer {
                working = false
                bg.end()
            }
            do {
                result = try await client.edit(image: main, refs: refData, prompt: text, quality: quality) { p in
                    jobProgress = p
                }
                pcOnline = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private var progressText: String {
        switch jobProgress {
        case .uploading: return "Sending to PC…"
        case .queued(let ahead): return ahead > 0 ? "Waiting (\(ahead) ahead)…" : "Starting…"
        case .running: return "Editing on PC…"
        case .reconnecting: return "Reconnecting…"
        case .downloading: return "Downloading result…"
        }
    }
}

/// Wraps UIApplication background time so the expiry handler and the normal
/// completion path can't both end (or leak) the same task.
@MainActor
final class BackgroundTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
