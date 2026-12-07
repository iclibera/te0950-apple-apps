import SwiftUI
import TE0950Core

private let accent = Color(red: 0.32, green: 0.91, blue: 0.76)
private let panel = Color(red: 0.065, green: 0.085, blue: 0.10)
private enum ViewerSheet: String, Identifiable { case settings; var id: String { rawValue } }

struct ViewerScreen: View {
    let model: ViewerModel
    @State private var sheet: ViewerSheet?
    @State private var fullScreen = false

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height
            if fullScreen {
                VideoSurface(model: model, fullScreen: $fullScreen).padding(8)
            } else {
            VStack(spacing: landscape ? 12 : 24) {
                header
                if landscape {
                    HStack(spacing: 16) {
                        VideoSurface(model: model, fullScreen: $fullScreen)
                        VStack(spacing: 12) {
                            status(compact: true)
                            metrics(compact: true)
                            Spacer(minLength: 0)
                            connectionButton(compact: true)
                        }.frame(width: 220)
                    }
                } else {
                    status(compact: false)
                    VideoSurface(model: model, fullScreen: $fullScreen)
                        .frame(minHeight: 180, maxHeight: 280)
                        .frame(maxWidth: .infinity)
                    metrics(compact: false)
                    relayNote
                    Spacer(minLength: 0)
                    connectionButton(compact: false)
                }
            }
            .padding(landscape ? 16 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.025, green: 0.035, blue: 0.045))
            }
        }
        .sheet(item: $sheet) { _ in ConnectionSettings(model: model) }
        .onChange(of: sheet) { _, value in if value != nil { model.disconnect() } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "viewfinder")
                .font(.system(size: 26, weight: .medium)).foregroundStyle(accent)
                .padding(10).background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text("TE0950 Vision").font(.title3.weight(.semibold))
                Text("BOARD VIDEO MONITOR").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(2).foregroundStyle(.secondary)
            }
            Spacer()
            Button { sheet = .settings } label: {
                Image(systemName: "slider.horizontal.3").font(.title3)
                    .frame(width: 44, height: 44).background(.white.opacity(0.06), in: Circle())
            }.tint(.white).accessibilityLabel("Connection settings").accessibilityIdentifier("settings")
        }
    }

    private func status(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(spacing: 8) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(statusTitle).font(.system(size: compact ? 10 : 11, weight: .bold, design: .monospaced)).tracking(1)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if model.isMock {
                    Text("MOCK").font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.orange.opacity(0.2), in: Capsule()).foregroundStyle(.orange)
                }
            }.foregroundStyle(statusColor)
            Text(model.boardStatus + " · " + model.network).font(.caption2).foregroundStyle(.secondary)
            Text(model.message).font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary)
                .lineLimit(compact ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("connectionMessage")
            if let error = model.lastVideoError {
                Text("Last video attempt: " + error).font(.system(size: compact ? 10 : 12))
                    .foregroundStyle(.orange).lineLimit(compact ? 3 : nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusTitle: String {
        switch model.health {
        case .disconnected: "DISCONNECTED"
        case .waiting: model.reconnectIn == nil ? "WAITING FOR VIDEO" : "RECONNECTING"
        case .live: model.isMock ? "LIVE MOCK VIDEO" : "LIVE BOARD VIDEO"
        case .stale: "STALE · NOT LIVE"
        case .offline: "VIDEO SOURCE OFFLINE"
        }
    }
    private var statusColor: Color {
        switch model.health {
        case .live: accent
        case .offline, .stale: .orange
        case .waiting: .yellow
        case .disconnected: .secondary
        }
    }

    private func metrics(compact: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
            MetricTile(title: model.transportKind == .httpsRelay ? "RECEIVED JPEG" : "RECEIVED H264", value: model.receivedFPS > 0 ? rate(model.receivedFPS) : "—", unit: "fps", icon: "play.rectangle", compact: compact)
            MetricTile(title: "DETECTIONS", value: rate(model.state?.yolo_hz), unit: "Hz", icon: "scope", compact: compact)
            MetricTile(title: "CAMERA", value: rate(model.state?.camera_fps), unit: "fps", icon: "camera", compact: compact)
            MetricTile(title: "BOARD", value: rate(model.state?.temperature_c), unit: "°C", icon: "thermometer.medium", compact: compact)
        }.opacity(model.health == .live ? 1 : 0.55)
        .accessibilityLabel(model.health == .live ? "Current board metrics" : "Last reported board metrics, source not live")
    }

    private func rate(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }

    private var relayNote: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(accent.opacity(0.8))
            VStack(alignment: .leading, spacing: 5) {
                Text(model.state?.model ?? "Your board. Your vision.").font(.subheadline.weight(.medium))
                Text("\(model.transportLabel). Recognition runs on TE0950. Keep the Windows video relay powered on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.top, 4)
    }

    private func connectionButton(compact: Bool) -> some View {
        Button {
            if model.connected { model.disconnect() }
            else if model.serverURL.isEmpty || !model.hasStoredKey(for: model.serverURL) { sheet = .settings }
            else { model.connect() }
        } label: {
            Label(model.connected ? "Disconnect" : "Connect to board", systemImage: model.connected ? "stop.fill" : "bolt.horizontal.fill")
                .font(.system(size: compact ? 13 : 15, weight: .semibold)).frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 11 : 15)
                .foregroundStyle(model.connected ? Color.white : Color.black)
                .background(model.connected ? Color.white.opacity(0.08) : accent, in: RoundedRectangle(cornerRadius: 14))
        }.accessibilityIdentifier("connectDisconnect")
    }
}

private struct MetricTile: View {
    let title: String
    let value: String
    let unit: String
    let icon: String
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 10) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title).tracking(0.4).lineLimit(1).minimumScaleFactor(0.7)
            }.font(.system(size: compact ? 8 : 9, weight: .semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: compact ? 20 : 24, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(compact ? 10 : 13)
            .background(panel, in: RoundedRectangle(cornerRadius: 13))
            .accessibilityElement(children: .combine)
    }
}

private struct VideoSurface: View {
    let model: ViewerModel
    @Binding var fullScreen: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.isMock ? "SIMULATED SOURCE" : "TE0950 / VERSAL").tracking(1)
                Spacer()
                if model.health == .live { Text("LIVE").foregroundStyle(accent) }
                Button { fullScreen.toggle() } label: {
                    Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 40, height: 30)
                }.accessibilityLabel(fullScreen ? "Exit full screen" : "Full screen video")
            }.font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65)).padding(.horizontal, 14).frame(height: 30)
            GeometryReader { geometry in
                ZStack {
                    if let track = model.videoTrack {
                        NativeVideoView(track: track)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .opacity(model.health == .live ? 1 : 0.18)
                            .accessibilityLabel(model.health == .live ? "Received annotated video" : "Last frame, not live")
                    }
                    if let image = model.relayImage {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .opacity(model.health == .live ? 1 : 0.18)
                            .accessibilityLabel(model.health == .live ? "Received annotated video" : "Last frame, not live")
                    }
                    if model.health != .live {
                        VStack(spacing: 14) {
                            Image(systemName: model.health == .stale ? "clock.badge.exclamationmark" : "video.slash")
                                .font(.system(size: 30, weight: .ultraLight)).foregroundStyle(accent.opacity(0.75))
                            Text(placeholderTitle).font(.subheadline.weight(.medium))
                            Text(placeholderDetail).font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).frame(maxWidth: 260)
                        }.padding(20).frame(width: geometry.size.width, height: geometry.size.height)
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height).clipped()
            }
            HStack {
                if model.receiver.width > 0 {
                    Text("\(model.receiver.width) × \(model.receiver.height)")
                    Spacer()
                    Text("\(Int(model.receivedFPS)) received fps")
                } else { Text("ANNOTATED AT SOURCE"); Spacer() }
            }.font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65)).padding(.horizontal, 14).frame(height: 28)
        }.background(.black).clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.09), lineWidth: 1))
    }
    private var placeholderTitle: String {
        switch model.health {
        case .stale: "Video is stale"
        case .offline: "Waiting for board video"
        case .waiting: "Establishing video"
        case .disconnected, .live: "A window into your board"
        }
    }
    private var placeholderDetail: String {
        model.health == .disconnected ? "Connect to receive annotated video from your home source." : "Fresh frames and board status are required before video is shown as live."
    }
}
