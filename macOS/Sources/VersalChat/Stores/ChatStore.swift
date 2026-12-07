import SwiftUI
import VersalCore

@MainActor final class ChatStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var replica = Replica()
    @Published var device: Device?
    @Published var selected: String?
    @Published var connected = false
    @Published var connection = "Not configured"
    @Published var notice = ""
    @Published var local = LocalState()
    @Published var pagination: [String:String] = [:]
    @Published var busy = false
    @Published var cancellation: Set<String> = []
    @Published var shared: Bool { didSet { UserDefaults.standard.set(shared,forKey:"sharedView"); if shared { follow(replica.view) } } }
    @Published var server: String
    private var api: APIClient?
    private var stream: Task<Void,Never>?
    private var generation = UUID()
    private var pumping = false
    private var storageOK = true
    private var observations = ObservationLog()
    init() {
        server = UserDefaults.standard.string(forKey:"server") ?? ""
        shared = UserDefaults.standard.object(forKey:"sharedView") as? Bool ?? true
        do { local = try LocalState.load(); try local.save() } catch { storageOK = false; notice = "Local request storage is unavailable. Sending is disabled to prevent duplicate requests." }
    }
    var draftKey: String { selected ?? "new" }
    var draft: String { get { local.drafts[draftKey] ?? "" } set { local.drafts[draftKey] = newValue; persist() } }
    var rows: [Message] { replica.rows(selected) }
    var currentPending: [PendingOperation] { local.pending.filter { $0.endpoint == server } }
    var canSend: Bool { connected && selected != nil && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && draft.utf8.count <= 4096 && currentPending.isEmpty && storageOK }
    func persist() { do { try local.save() } catch { storageOK = false; notice = "Could not save local requests. Sending is disabled; keep this window open." } }
    func start() async {
        guard api == nil, !server.isEmpty else { return }
        connection = "Reading saved Keychain credential…"
        do { guard let key = try await Keychain.readAsync(server) else { connection = "Configure access key in Settings"; return }; try await activate(APIClient(base:APIClient.validate(server),key:key)) }
        catch {
            ConnectionDiagnostics.record(error)
            connection = "Disconnected"; notice = safeError(error)
            if let h = error as? HTTPFailure, h.status == 401 { return }
            stream = Task { [weak self] in
                try? await Task.sleep(for:.seconds(3))
                guard !Task.isCancelled else { return }; await self?.start()
            }
        }
    }
    func configure(address: String, key entered: String) async throws {
        guard !pumping else { notice = "Resolve pending requests before changing the server."; throw ClientError.invalidResponse }
        let url = try APIClient.validate(address)
        let address = url.absoluteString.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        guard local.pending.isEmpty || address == server else { notice = "Resolve pending requests before changing the server."; throw ClientError.invalidResponse }
        let key: String
        if entered.isEmpty && address == server { key = try await Keychain.readAsync(server) ?? "" } else { key = entered }
        try APIClient.validateKey(key)
        let candidate = APIClient(base:url,key:key)
        let snapshot: Snapshot = try await candidate.call("GET","/api/v1/state")
        guard snapshot.api_version == 1 else { throw ClientError.incompatibleAPI }
        try await Keychain.saveAsync(key,account:address)
        server = address; UserDefaults.standard.set(address,forKey:"server")
        await install(candidate,snapshot)
    }
    private func activate(_ client: APIClient) async throws {
        connection = "Connecting…"
        let snapshot: Snapshot = try await client.call("GET","/api/v1/state")
        guard snapshot.api_version == 1 else { throw ClientError.incompatibleAPI }
        await install(client,snapshot)
    }
    private func install(_ client: APIClient, _ snapshot: Snapshot) async {
        stream?.cancel(); generation = UUID(); api = client
        replica.reset(cursor:snapshot.event_cursor,view:snapshot.view); conversations = snapshot.conversations; device = snapshot.device; pagination = [:]
        connected = true; connection = "Connected · HTTPS"; notice = ""
        if shared { selected = snapshot.view.selected_conversation_id }; if let selected { await load(selected) }
        launchStream(); await retryPending()
    }
    func reconnect() {
        stream?.cancel(); generation = UUID(); connected = false; connection = "Reconnecting…"
        guard api != nil else { Task { await start() }; return }; launchStream()
    }
    func suspend() { stream?.cancel(); generation = UUID(); connected = false; connection = "Mac sleeping" }
    private func launchStream() {
        guard let api else { return }; let token = generation
        stream = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self, self.generation == token else { return }
                do {
                    try await api.events(after:self.replica.cursor,onOpen:{ [weak self] in
                        await self?.opened(token)
                    },receive:{ [weak self] event in await self?.apply(event,token:token) })
                } catch {
                    if Task.isCancelled || self.generation != token { return }
                    ConnectionDiagnostics.record(error)
                    self.connected = false; self.connection = "Disconnected · retrying"; self.notice = safeError(error)
                    if let h = error as? HTTPFailure, h.status == 401 { self.connection = "Access key rejected"; return }
                }
                let seconds = min(30.0,pow(2.0,Double(min(attempt,5)))) + Double.random(in:0...0.5); attempt += 1
                try? await Task.sleep(for:.seconds(seconds))
            }
        }
    }
    private func opened(_ token: UUID) {
        guard generation == token else { return }; connected = true; connection = "Connected · HTTPS"; notice = ""
        observations.connections += 1; observations.save()
        Task { await retryPending() }
    }
    private func apply(_ change: Change, token: UUID) {
        guard token == generation, replica.apply(change) else { return }
        observations.record(change,active:replica.messages.values.contains { $0.active && $0.role == "assistant" },connected:connected)
        switch change.payload {
        case .conversation(let c): conversations.removeAll { $0.id == c.id }; conversations.insert(c,at:0)
        case .view(let v): if shared && v.revision == replica.view.revision { follow(v) }
        case .device(let d): device = d
        case .cancel(let id): cancellation.insert(id)
        case .message(let m): if !m.active, let job = m.job_id { cancellation.remove(job) }
        default: break
        }
    }
    private func follow(_ view: WorkspaceView) { guard selected != view.selected_conversation_id else { return }; selected = view.selected_conversation_id; if let selected { Task { await load(selected) } } }
    func load(_ id: String, older: Bool = false) async {
        guard let api else { return }; let token = generation
        var path = "/api/v1/conversations/\(id)/messages?limit=200"
        if older { guard let before = pagination[id], let value = before.addingPercentEncoding(withAllowedCharacters:.urlQueryAllowed) else { return }; path += "&before=" + value }
        do { let page: MessagePage = try await api.call("GET",path); guard token == generation else { return }; for m in page.messages { replica.merge(m) }; pagination[id] = page.has_more ? page.before : nil }
        catch { if token == generation { notice = safeError(error) } }
    }
    func choose(_ id: String?) async {
        selected = id; if let id { await load(id) }
        guard shared, let api else { return }
        let token = generation
        do {
            let result: ViewResponse = try await api.call("PUT","/api/v1/view",body:jsonBody(["client_id":local.clientID,"selected_conversation_id":id as Any? ?? NSNull(),"if_revision":replica.view.revision]))
            if token == generation, replica.accept(result.view) { follow(result.view) }
        } catch {
            guard token == generation else { return }
            if let h = error as? HTTPFailure, h.status == 409, let view = h.body?.view { if replica.accept(view) { follow(view) }; notice = "Shared selection changed on another client. Following the current selection." }
            else { notice = safeError(error) }
        }
    }
    private func enqueue(path: String, body: [String:Any], sourceKey: String? = nil, draft: String? = nil) async {
        guard storageOK, connected else { return }
        do {
            var body = body; body["client_id"] = local.clientID; body["client_request_id"] = UUID().uuidString
            local.pending.append(PendingOperation(endpoint:server,method:"POST",path:path,body:try jsonBody(body),sourceKey:sourceKey,draft:draft)); persist()
            guard storageOK else { return }; await retryPending()
        } catch { notice = safeError(error) }
    }
    func newChat() async { guard currentPending.isEmpty else { return }; await enqueue(path:"/api/v1/conversations",body:["title":"New conversation"]) }
    func send() async { guard canSend, let selected else { return }; await enqueue(path:"/api/v1/conversations/\(selected)/messages",body:["content":draft],sourceKey:draftKey,draft:draft) }
    func cancel(_ job: String) async { guard !cancellation.contains(job) else { return }; await enqueue(path:"/api/v1/jobs/\(job)/cancel",body:[:]) }
    func retryPending() async {
        guard !pumping, storageOK, connected, let api else { return }; pumping = true; busy = true
        defer { pumping = false; busy = false }
        while let op = local.pending.first(where:{ $0.endpoint == server }) {
            do {
                if op.path == "/api/v1/conversations" {
                    let result: Created = try await api.call(op.method,op.path,body:op.body)
                    conversations.removeAll { $0.id == result.conversation.id }; conversations.insert(result.conversation,at:0)
                    await choose(result.conversation.id)
                } else if op.path.hasSuffix("/cancel") {
                    let result: CancelResponse = try await api.call(op.method,op.path,body:op.body)
                    if result.cancel_requested && !replica.messages.values.contains(where:{ $0.job_id == result.job_id && !$0.active && $0.role == "assistant" }) { cancellation.insert(result.job_id) }
                } else {
                    let result: Sent = try await api.call(op.method,op.path,body:op.body); replica.merge(result.user_message); replica.merge(result.assistant_message)
                    if let k = op.sourceKey, local.drafts[k] == op.draft { local.drafts[k] = "" }
                }
                local.pending.removeAll { $0.id == op.id }; persist(); if !storageOK { return }
            } catch {
                // Ambiguous network outcomes retain exact body and logical identity across relaunch.
                if let h = error as? HTTPFailure, [400,404,409,413].contains(h.status) {
                    local.pending.removeAll { $0.id == op.id }; persist(); notice = safeError(error) + " Request rejected; your draft is retained."; return
                }
                notice = safeError(error) + " Pending request retained; Retry uses its original ID."
                return
            }
        }
    }
}
