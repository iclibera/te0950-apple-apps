import SwiftUI
import VersalCore

struct ChatView: View {
    @ObservedObject var store: ChatStore
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                Text(verbatim:store.conversations.first(where:{$0.id == store.selected})?.title ?? "Chat with your Versal").font(.title2.bold())
                Text(store.connection).font(.caption).foregroundStyle(store.connected ? Color.secondary : .orange)
            }.padding(22)
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:22) {
                    if let id = store.selected, store.pagination[id] != nil { Button("Load earlier messages") { Task { await store.load(id,older:true) } }.frame(maxWidth:.infinity) }
                    if store.rows.isEmpty {
                        VStack(spacing:18) {
                            Image(systemName:"bubble.left.and.bubble.right").font(.system(size:64,weight:.ultraLight)).foregroundStyle(.teal)
                            Text("Chat with your Versal").font(.largeTitle.bold())
                            Text(store.server.isEmpty ? "Open Settings to connect to your home server." : "Create or select a conversation to begin.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                            Button("New Chat") { Task { await store.newChat() } }.disabled(!store.connected)
                        }.frame(maxWidth:.infinity,minHeight:320)
                    }
                    ForEach(store.rows) { message in MessageView(message:message,waiting:message.job_id.map { store.cancellation.contains($0) } ?? false) { if let job = message.job_id { Task { await store.cancel(job) } } } }
                }.padding(22)
            }.defaultScrollAnchor(.bottom).id(store.selected)
            Divider()
            VStack(alignment:.leading,spacing:10) {
                if !store.notice.isEmpty { Text(verbatim:store.notice).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                if !store.currentPending.isEmpty { HStack { Text("Pending request saved locally").font(.caption); Spacer(); Button("Retry") { Task { await store.retryPending() } }.disabled(!store.connected || store.busy) } }
                HStack(alignment:.bottom,spacing:12) {
                    TextEditor(text:Binding(get:{store.draft},set:{store.draft = $0})).font(.body).frame(height:72).scrollContentBackground(.hidden).accessibilityLabel("Message")
                        .disabled(!store.currentPending.isEmpty)
                    Button { Task { await store.send() } } label: { Image(systemName:"paperplane.fill").padding(8) }.buttonStyle(.borderedProminent).disabled(!store.canSend || store.busy).keyboardShortcut(.return,modifiers:.command).help("Send (⌘Return)")
                }.padding(10).background(.quaternary.opacity(0.35),in:RoundedRectangle(cornerRadius:10))
                Text("Runs on TE0950 · ⌘Return to send · \(store.draft.utf8.count)/4096 bytes").font(.caption).foregroundStyle(.secondary)
            }.padding(18)
        }
    }
}
struct MessageView: View {
    let message: Message; let waiting: Bool; let cancel: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack { Text(message.role == "user" ? "You" : "Versal").font(.headline); Spacer(); Text(message.status == "streaming" ? "Generating" : message.status.capitalized).font(.caption).foregroundStyle(.secondary) }
            Text(verbatim:message.content.isEmpty ? (message.status == "queued" ? "Waiting for the board…" : message.active ? "Generating…" : "No response text.") : message.content).id(message.revision).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            if let error = message.error { Text(verbatim:error).font(.caption).foregroundStyle(.orange) }
            if message.active { Button(waiting ? "Cancellation requested — awaiting device" : "Cancel response",action:cancel).disabled(waiting).font(.caption) }
        }.padding(16).background(message.role == "user" ? Color.teal.opacity(0.08) : Color.clear,in:RoundedRectangle(cornerRadius:12))
    }
}
