import SwiftUI
import VersalCore

struct SettingsView: View {
    @ObservedObject var store: ChatStore
    @State private var address = ""
    @State private var key = ""
    @State private var status = ""
    @State private var busy = false
    var body: some View {
        Form {
            Section("Home server") {
                TextField("HTTPS server address",text:$address).textContentType(.URL).autocorrectionDisabled()
                SecureField("CLIENT access key",text:$key).textContentType(.password)
                Text("Copy the verified HTTPS address and CLIENT key from the home Windows app’s Settings. Connect Tailscale to the same private network first. The key is stored in macOS Keychain.").font(.callout).foregroundStyle(.secondary)
                Text("Leave the key blank to keep the saved key for the current address.").font(.caption).foregroundStyle(.secondary)
                Button(busy ? "Validating…" : "Validate & Save") {
                    busy = true; status = "Validating the HTTPS service…"
                    Task {
                        do { try await store.configure(address:address,key:key); status = "Connected. Configuration saved; key stored in Keychain." }
                        catch { ConnectionDiagnostics.record(error); status = error is Keychain.Failure ? "Keychain could not save the key. Configuration was not replaced." : safeError(error) }
                        if status.hasPrefix("Connected.") { key = "" }; busy = false
                    }
                }.disabled(busy)
                if !status.isEmpty { Text(verbatim:status).font(.callout).textSelection(.enabled) }
            }
            Section("Simultaneous use") { Toggle("Shared view",isOn:$store.shared); Text("Windows and Mac follow the same conversation. Drafts, focus, scrolling and window layout stay local.").font(.caption).foregroundStyle(.secondary) }
        }.formStyle(.grouped).padding().frame(width:560,height:440).onAppear { address = store.server }.onDisappear { key = "" }
    }
}
