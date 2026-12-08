import SwiftUI

/// Settings (opened from the album's gear button): the privacy screen, defaults for the other tabs, and the PC.
/// Everything here is stored on this phone only.
struct SettingsView: View {
    let client: GatewayClient
    let onUnpair: () -> Void

    @AppStorage(CoverSettings.enabled) private var coverEnabled = true
    @AppStorage(CoverSettings.idleSeconds) private var idleSeconds = 3
    @AppStorage(CoverSettings.onBackground) private var coverOnBackground = true
    @AppStorage(CoverSettings.onLaunch) private var coverOnLaunch = true
    @AppStorage(SavePromptBox.key) private var savePrompt = true
    @AppStorage("imageQuality") private var imageQuality: Quality = .fast
    @AppStorage("videoQuality") private var videoQuality: Quality = .fast
    @AppStorage(Playback.speedKey) private var speed = 1.0
    @AppStorage("textModel") private var textModel = "hermes"
    @AppStorage("textWords") private var textWords = 120
    @State private var refreshStatus = 0
    @State private var confirmUnpair = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Privacy screen", isOn: $coverEnabled)
                    if coverEnabled {
                        Picker("Show after idle for", selection: $idleSeconds) {
                            ForEach(CoverSettings.idleChoices, id: \.self) { Text(CoverSettings.label($0)).tag($0) }
                        }
                        Toggle("Show when leaving the app", isOn: $coverOnBackground)
                        Toggle("Show when the app opens", isOn: $coverOnLaunch)
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Covers the app when nobody touches or types for this long.")
                }

                Section {
                    NavigationLink("Notes word") { NotesWordView() }
                    NavigationLink("Title word") { TitleWordView(client: client) }
                } header: {
                    Text("Codes")
                } footer: {
                    Text("Each is typed right after the date.")
                }

                Section("Image") {
                    Picker("Quality", selection: $imageQuality) {
                        ForEach(Quality.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Save typed prompts", isOn: $savePrompt)
                }

                Section("Video") {
                    Picker("Quality", selection: $videoQuality) {
                        ForEach(Quality.allCases) { Text($0.videoLabel).tag($0) }
                    }
                    Picker("Playback speed", selection: $speed) {
                        ForEach(Playback.speeds, id: \.self) { Text(Playback.label($0)).tag($0) }
                    }
                }

                Section("Prompt") {
                    Picker("Model", selection: $textModel) {
                        ForEach(TextModel.known) { Text($0.name).tag($0.id) }
                    }
                    Picker("Length", selection: $textWords) {
                        ForEach(PromptView.lengths, id: \.self) { Text("About \($0) words").tag($0) }
                    }
                }

                Section("PC") {
                    ConnectionBar(client: client, refresh: refreshStatus)
                    Button("Check connection") { refreshStatus += 1 }
                    Button("Unpair this PC", role: .destructive) { confirmUnpair = true }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Unpair this PC?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive, action: onUnpair)
            } message: {
                Text("You'll need a new pairing code from the PC to connect again.")
            }
        }
    }
}

/// Changes the word typed after the date on the Notes screen (kept on this phone).
private struct NotesWordView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var word = ""
    @State private var again = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                SecureField("New word", text: $word)
                SecureField("New word again", text: $again)
            } footer: {
                Text("1 to 32 letters or digits. Upper and lower case count.")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Section {
                Button("Save") {
                    guard NotesWord.isValid(word) else { message = "Use 1 to 32 letters or digits."; return }
                    guard word == again else { message = "The two words don't match."; return }
                    NotesWord.set(word)
                    dismiss()
                }
                .disabled(word.isEmpty)
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("Notes word")
    }
}

/// Changes the word typed after the date for the title code. Checked and
/// stored (hashed) on the PC, so it needs the current full code.
private struct TitleWordView: View {
    let client: GatewayClient
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var word = ""
    @State private var again = ""
    @State private var message: String?
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                SecureField("Current code (date and word)", text: $current)
            }
            Section {
                SecureField("New word", text: $word)
                SecureField("New word again", text: $again)
            } footer: {
                Text("1 to 32 letters or digits. Upper and lower case count.")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Section {
                Button {
                    save()
                } label: {
                    if saving { ProgressView() } else { Text("Save") }
                }
                .disabled(saving || current.isEmpty || word.isEmpty)
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .navigationTitle("Title word")
    }

    private func save() {
        guard NotesWord.isValid(word) else { message = "Use 1 to 32 letters or digits."; return }
        guard word == again else { message = "The two words don't match."; return }
        Keyboard.hide()
        saving = true
        message = nil
        Task {
            defer { saving = false }
            do {
                switch try await client.changeGalleryWord(password: current, word: word) {
                case .unlocked:
                    dismiss()
                case .wrongPassword:
                    current = ""
                    message = "The current code is wrong."
                case .lockedOut(let seconds):
                    current = ""
                    message = "Too many tries. Wait \(max(1, seconds / 60)) min."
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
