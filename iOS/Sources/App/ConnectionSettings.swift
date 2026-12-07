import SwiftUI
import TE0950Core

struct ConnectionSettings: View {
    let model: ViewerModel
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var key = ""
    @State private var videoPreference: VideoPreference = .automatic
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://vision.camtable.co.uk", text: $url)
                        .keyboardType(.URL).textContentType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Server base URL").accessibilityIdentifier("serverURL")
                } header: { Text("HTTPS service") } footer: {
                    Text("Your phone needs no VPN or service-account login. The home video relay must remain powered on.")
                }
                Section {
                    Picker("Video mode",selection:$videoPreference) {
                        ForEach(VideoPreference.allCases,id:\.self) { preference in
                            Text(preference.title).tag(preference)
                        }
                    }.accessibilityIdentifier("videoPreference")
                } footer: {
                    Text("Automatic chooses the qualified video path. Direct H264 selects the native stream and may not connect on restrictive networks.")
                }
                Section {
                    SecureField(model.hasStoredKey(for: url) ? "Saved in Keychain · enter to replace" : "CLIENT key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive().accessibilityIdentifier("clientKey")
                } header: { Text("Authentication") } footer: {
                    Text("Your CLIENT key is stored in this app’s iOS Keychain for this server. Leave blank to keep the saved key.")
                }
                if let previous = model.legacyServerURL {
                    Section { Button("Use previous private profile") { url = previous } }
                }
                Section {
                    Label("HTTPS certificate validation enabled", systemImage: "lock.shield")
                    Label("Windows video relay stays powered on", systemImage: "desktopcomputer")
                }.font(.footnote).foregroundStyle(.secondary)
                if let error {
                    Section { Text(error).foregroundStyle(.orange).accessibilityIdentifier("settingsError") }
                }
                if model.hasStoredKey(for: model.serverURL) {
                    Section {
                        Button("Remove saved CLIENT key", role: .destructive) {
                            do { try model.forgetKey(); key = ""; dismiss() }
                            catch { self.error = ViewerModel.safeMessage(error) }
                        }
                    }
                }
            }
            .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { key = ""; dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try model.saveSettings(url: url, replacementKey: key, videoPreference:videoPreference); key = ""; dismiss() }
                        catch { self.error = ViewerModel.safeMessage(error) }
                    }.fontWeight(.semibold).accessibilityIdentifier("saveSettings")
                }
            }
            .onAppear { url = model.serverURL; videoPreference = model.videoPreference }
            .onDisappear { key = "" }
        }.tint(Color(red: 0.32, green: 0.91, blue: 0.76))
    }
}
