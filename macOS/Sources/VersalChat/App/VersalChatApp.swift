import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps:true) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main struct VersalChatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = ChatStore()
    var body: some Scene {
        WindowGroup("Versal Chat") { ContentView(store:store).task { await store.start() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.willSleepNotification)) { _ in store.suspend() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)) { _ in store.reconnect() }
        }.defaultSize(width:1180,height:760)
        .commands { CommandGroup(after:.newItem) { Button("New Chat") { Task { await store.newChat() } }.keyboardShortcut("n").disabled(!store.connected) }; CommandMenu("Connection") { Button("Reconnect") { store.reconnect() }.keyboardShortcut("r",modifiers:[.command,.shift]) } }
        Settings { SettingsView(store:store) }
    }
}
