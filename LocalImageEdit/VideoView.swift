import PhotosUI
import SwiftUI
import UIKit

/// Photo → 5-second video, made on the PC (Wan 2.2). "Extend +5 s" continues
/// the video from its last frame, up to the PC's limit (50 s).
/// Tapping the "Local Video" title 5 times opens the hidden album.
struct VideoView: View {
    let client: GatewayClient
    let onUnpair: () -> Void
    let onOpenAlbum: () -> Void
    /// A photo picked in the hidden album to start a video from.
    @Binding var incoming: IncomingPhoto?
    /// A video picked in the hidden album to extend.
    @Binding var incomingVideo: IncomingVideo?
    /// A prompt written in the Prompt tab.
    @Binding var incomingPrompt: String?

    /// The video on screen, and how the PC finds it to extend it.
    struct Current {
        enum Extend { case job(String), album(name: String, key: String) }
        let url: URL
        let seconds: Double
        let parts: Int
        let canExtend: Bool
        let extend: Extend
    }

    @EnvironmentObject private var network: NetworkMonitor
    /// A job still running on the PC; picked up again if the app was closed.
    @AppStorage("pendingVideoJob") private var pendingJob = ""
    @State private var pick: PhotosPickerItem?
    @State private var source: UIImage?
    @State private var prompt = ""
    /// Keep typed prompts in the hidden album's Prompts list (on by default).
    @AppStorage(SavePromptBox.key) private var savePrompt = true
    @AppStorage("videoQuality") private var quality: Quality = .fast
    @State private var current: Current?
    @State private var working = false
    @State private var startedAt = Date()
    @State private var jobProgress: JobProgress = .uploading
    @State private var error: String?
    @State private var note: String?
    @State private var health: HealthInfo?
    @State private var refreshStatus = 0
    @State private var confirmStop = false
    @State private var stopping = false

    private var maxSeconds: Int { health?.videoMaxSeconds ?? 20 }
    private var maxParts: Int { max(1, maxSeconds / 5) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 5 taps on the title opens the hidden album (photos and videos).
                    HiddenTitle(text: "Local Video", onSecret: onOpenAlbum)
                    ConnectionBar(client: client, refresh: refreshStatus) { health = $0 }
                    if let h = health, h.ok, !h.video {
                        Label("The video models aren't installed on the PC yet.", systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    preview
                    if current == nil {
                        PhotosPicker(selection: $pick, matching: .images) {
                            Label(source == nil ? "Choose photo" : "Change photo", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                    }
                    TextField(current == nil
                              ? "Describe the motion, e.g. “she turns to the camera and smiles, hair moving in the wind”"
                              : "What happens in the next 5 s, e.g. “she walks out of the frame”",
                              text: $prompt, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                    SavePromptBox(on: $savePrompt)
                    Picker("Quality", selection: $quality) {
                        ForEach(Quality.allCases) { Text($0.videoLabel).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Button(action: run) {
                        HStack {
                            if working { ProgressView().tint(.white) }
                            Text(working ? progressText : (current == nil ? "Make 5-second video" : "Extend +5 s")).bold()
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canRun)
                    if working {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text("\(clock(ctx.date.timeIntervalSince(startedAt))) · you can lock the phone or close the app. The PC keeps working.")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if !pendingJob.isEmpty {
                            Button(role: .destructive) { confirmStop = true } label: {
                                HStack {
                                    if stopping { ProgressView() }
                                    Label(stopping ? "Stopping…" : "Stop", systemImage: "stop.circle")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(stopping)
                        }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    if current == nil, !working, let note { Text(note).font(.callout).foregroundStyle(.secondary) }
                    if current != nil && !working { resultActions }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .confirmationDialog("Stop this video?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Stop", role: .destructive, action: stop)
            } message: {
                Text("The PC stops making it and nothing is kept.")
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Check connection") { refreshStatus += 1 }
                        Button("Unpair this PC", role: .destructive, action: onUnpair)
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .onChange(of: pick) { _, item in Task { await loadPhoto(item) } }
            .onChange(of: incoming) { _, _ in takeIncoming() }
            .onChange(of: incomingVideo) { _, _ in takeIncoming() }
            .onChange(of: incomingPrompt) { _, _ in takeIncoming() }
            .onAppear(perform: takeIncoming)
            .task { resumePending() }
        }
    }

    // MARK: sections

    @ViewBuilder private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground))
            if let current {
                LoopingVideo(url: current.url)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let source {
                Image(uiImage: source).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Label("Choose a photo to animate", systemImage: "film").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 260)
        .frame(height: current == nil ? nil : 440)
    }

    private var resultActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let c = current {
                Text("\(Int(c.seconds.rounded())) s video · part \(c.parts) of \(maxParts)")
                    .font(.footnote).foregroundStyle(.secondary)
                if !c.canExtend {
                    Text("This video is at the \(maxSeconds)-second maximum.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("New video") { clearCurrent() }
                Spacer()
                Button("Save to Photos", action: save)
            }
            .buttonStyle(.bordered)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    // MARK: actions

    private var canRun: Bool {
        guard !working, network.blockReason == nil, health?.video != false,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if let current { return current.canExtend }
        return source != nil
    }

    private func takeIncoming() {
        if let photo = incoming {
            incoming = nil
            source = photo.image
            prompt = ""
            if !working { clearCurrent() }
        }
        if let v = incomingVideo {
            incomingVideo = nil
            if working {
                TempFiles.remove(v.url)   // finish the running job first
                error = "A video is still being made. Try again when it's done."
            } else {
                // Shown here, ready to extend.
                showAlbumVideo(v.item, key: v.key, url: v.url)
            }
        }
        // Last, so a photo or video handed over at the same time doesn't clear it.
        if let text = incomingPrompt {
            incomingPrompt = nil
            prompt = text
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem?) async {
        guard let item, let data = try? await item.loadTransferable(type: Data.self),
              let img = UIImage(data: data) else { return }
        source = img
        clearCurrent()
    }

    private func run() {
        Keyboard.hide()
        if let why = network.blockReason { error = why; return }  // re-check right before sending
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let src: VideoSource
        if let current {
            switch current.extend {
            case .job(let id): src = .extendJob(id)
            case .album(let name, let key): src = .extendAlbum(name: name, key: key)
            }
        } else {
            guard let source, let jpg = ImagePrep.jpeg(source) else { error = "Couldn't read the image."; return }
            src = .image(jpg)
        }
        working = true
        error = nil
        note = nil
        startedAt = Date()
        jobProgress = .uploading
        // Ask iOS for extra time so the upload can finish if the app goes to the background.
        let bg = BackgroundTask()
        bg.begin("upload-video")
        Task {
            defer {
                working = false
                bg.end()
            }
            do {
                let id = try await client.submitVideo(src, prompt: text, quality: quality, savePrompt: savePrompt)
                bg.end()
                pendingJob = id
                try await finish(id)
            } catch GatewayError.galleryLocked {
                self.error = "This video timed out. Open it again to extend it."
            } catch {
                showFailure(error)
            }
            stopping = false
            refreshStatus += 1
        }
    }

    /// Stop button: the PC stops the job; the wait below then ends with "Video stopped."
    private func stop() {
        let id = pendingJob
        guard !id.isEmpty, !stopping else { return }
        stopping = true
        Task {
            do {
                try await client.cancelJob(id)
            } catch {
                stopping = false
                self.error = error.localizedDescription
            }
        }
    }

    /// Waits for the job on the PC, then shows the finished video.
    private func finish(_ id: String) async throws {
        do {
            let r = try await client.waitVideo(id) { p in
                jobProgress = p
                if case .running(let elapsed) = p { startedAt = Date().addingTimeInterval(-elapsed) }
            }
            pendingJob = ""
            replaceCurrent(Current(url: r.fileURL, seconds: r.seconds, parts: r.parts,
                                   canExtend: r.canExtend, extend: .job(r.jobID)))
        } catch GatewayError.server(let msg) {
            pendingJob = ""   // failed or expired on the PC; nothing to resume
            throw GatewayError.server(msg)
        }
    }

    /// If the app was closed while a video was being made, pick it up again.
    private func resumePending() {
        guard !pendingJob.isEmpty, !working else { return }
        let id = pendingJob
        working = true
        startedAt = Date()
        jobProgress = .reconnecting
        Task {
            defer { working = false }
            do { try await finish(id) } catch { showFailure(error) }
            stopping = false
        }
    }

    private func showFailure(_ error: Error) {
        if stopping {
            note = "Stopped."
            self.error = nil
        } else {
            self.error = error.localizedDescription
        }
    }

    private func showAlbumVideo(_ item: VideoItem, key: String, url: URL) {
        replaceCurrent(Current(url: url, seconds: item.seconds, parts: item.parts,
                               canExtend: item.parts < maxParts, extend: .album(name: item.name, key: key)))
        source = nil
        prompt = ""
        error = nil
        note = nil
    }

    private func replaceCurrent(_ new: Current?) {
        if let old = current?.url, old != new?.url { TempFiles.remove(old) }
        current = new
    }

    private func clearCurrent() {
        replaceCurrent(nil)
        note = nil
        error = nil
    }

    private func save() {
        guard let url = current?.url, UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) else {
            note = "This video can't be saved to Photos."
            return
        }
        UISaveVideoAtPathToSavedPhotosAlbum(url.path, nil, nil, nil)
        note = "Saved. If iCloud Photos is on, Apple will sync it like any other video."
    }

    private var progressText: String {
        switch jobProgress {
        case .uploading: return "Sending to PC…"
        case .queued(let ahead): return ahead > 0 ? "Waiting (\(ahead) ahead)…" : "Starting…"
        case .running: return "Making video on PC…"
        case .reconnecting: return "Reconnecting…"
        case .downloading: return "Downloading video…"
        }
    }

    private func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
