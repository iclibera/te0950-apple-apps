import SwiftUI

struct ContentView: View {
    @ObservedObject var store: ChatStore
    var body: some View {
        NavigationSplitView {
            VStack(spacing:0) {
                HStack { Text("Conversations").font(.headline); Spacer(); Button { Task { await store.newChat() } } label: { Image(systemName:"plus") }.help("New Chat (⌘N)").disabled(!store.connected || !store.currentPending.isEmpty) }.padding()
                List(store.conversations,selection:Binding(get:{store.selected},set:{ id in Task { await store.choose(id) } })) { c in Label { Text(verbatim:c.title).lineLimit(2) } icon: { Image(systemName:"bubble.left") }.tag(c.id) }.listStyle(.sidebar)
                Divider()
                HStack { SettingsLink { Label("Settings",systemImage:"gearshape") }; Spacer() }.padding()
            }.navigationSplitViewColumnWidth(min:190,ideal:240,max:340)
        } detail: {
            HSplitView {
                ChatView(store:store).frame(minWidth:400)
                DeviceView(store:store).frame(minWidth:220,idealWidth:250,maxWidth:330)
            }
        }.frame(minWidth:900,minHeight:560).tint(Color(red:0.05,green:0.46,blue:0.43))
        .toolbar {
            ToolbarItem(placement:.principal) { Label("Versal Chat",systemImage:"bubble.left.and.bubble.right").font(.headline) }
            ToolbarItem { HStack { Text("Shared view"); Toggle("Shared view",isOn:$store.shared).labelsHidden().toggleStyle(.switch) }.help("Share conversation selection with Windows; drafts and scrolling stay on this Mac.") }
        }
    }
}
