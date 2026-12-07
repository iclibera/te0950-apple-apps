import SwiftUI

struct DeviceView: View {
    @ObservedObject var store: ChatStore
    var body: some View {
        TimelineView(.periodic(from:.now,by:1)) { context in
            let d = store.device
            let online = d?.isOnline(at:context.date,connected:store.connected) ?? false
            let fresh = d?.freshYOLO(at:context.date,connected:store.connected) ?? false
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    Text("Device").font(.title2.bold())
                    Label(online ? "Connected" : "Offline",systemImage:"circle.fill").foregroundStyle(online ? .teal : .secondary).padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
                    metric("Model",online ? d?.model ?? "—" : "—")
                    metric("YOLO updates/s",fresh ? number(d?.telemetry.yolo_hz) : "—")
                    metric("Temperature",online ? number(d?.telemetry.temperature_c,suffix:" °C") : "—")
                    metric("Camera fps",online ? number(d?.telemetry.camera_fps) : "—")
                    metric("Runtime",online ? d?.runtime ?? "—" : "—")
                    metric("Connection",online ? (d?.transport == "DA16600_WIFI_UART2" ? "Wi-Fi · DA16600" : d?.transport == "USB_UART_TEST" ? "USB test" : "Unknown") : "—")
                    Divider()
                    Text(!store.connected ? "Connect to the home service in Settings. Keep Tailscale connected." : !online ? "Board telemetry is missing or stale. Messages can queue at the home service." : !fresh ? "YOLO telemetry is stale or incomplete. Chat admission is controlled by the board." : d?.telemetry.chat_allowed == true ? "Fresh board telemetry. Chat admission allowed." : d?.telemetry.reason ?? "Chat admission paused.").font(.callout).foregroundStyle(.secondary)
                    SettingsLink { Label("Connection settings",systemImage:"gearshape") }
                    Button("Reconnect") { store.reconnect() }
                    Text("Inference runs on the Versal Arm CPU. Closing this app leaves the service and board running.").font(.caption).foregroundStyle(.secondary)
                }.padding(22)
            }
        }
    }
    func number(_ value: Double?,suffix: String = "") -> String { guard let value, value.isFinite else { return "—" }; return String(format:"%.1f",value) + suffix }
    func metric(_ label: String,_ value: String) -> some View { VStack(alignment:.leading,spacing:5) { Text(label).font(.caption).foregroundStyle(.secondary); Text(verbatim:value).id(value).textSelection(.enabled) } }
}
