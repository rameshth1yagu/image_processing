import SwiftUI

/// Settings tab: the privacy screen, defaults for the other tabs, and the PC.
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
            .confirmationDialog("Unpair this PC?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive, action: onUnpair)
            } message: {
                Text("You'll need a new pairing code from the PC to connect again.")
            }
        }
    }
}
