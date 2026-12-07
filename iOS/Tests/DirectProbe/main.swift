import Foundation
import TE0950Core

struct Settings: Decodable { let url: String; let key: String }
let settings = try JSONDecoder().decode(Settings.self, from: FileHandle.standardInput.readDataToEndOfFile())
let endpoint = try ServerEndpoint(settings.url, allowLocalMock: true)
let api = VisionAPI(endpoint: endpoint, key: settings.key, clientID:UUID())
func mode(_ value: String) async throws {
    var request = try endpoint.request(path: "mock/mode", key: settings.key)
    request.httpMethod = "POST"
    request.httpBody = try JSONSerialization.data(withJSONObject: ["mode":value])
    _ = try await URLSession.shared.data(for: request)
}
func expect(_ error: DirectVideoError, _ action: () async throws -> Void) async throws {
    do { try await action(); fatalError("Expected bounded contract rejection") }
    catch let actual as DirectVideoError { precondition(actual == error) }
}
let syntheticOffer = "v=0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\na=rtpmap:96 H264/90000\r\na=fingerprint:sha-256 AA\r\na=recvonly\r\na=candidate:1 1 udp 1 192.0.2.1 1234 typ host\r\n"
try await VisionAPI(endpoint:endpoint,key:"").health()
try await api.health()
let state = try await api.state(); precondition(!state.online && state.camera_fps == nil)
// Before advertisement, and after rollback/disabled support, no instance header is sent.
let initial = try await api.offer(syntheticOffer); try await api.delete(initial.session_id)
_ = try await api.media()
for descriptorMode in ["legacy", "header-only"] {
    try await mode(descriptorMode); _ = try await api.media()
    let legacy = try await api.offer(syntheticOffer); try await api.delete(legacy.session_id)
}
try await mode("normal"); _ = try await api.media()
for status in [401,403,409,429,502,503] {
    try await mode("http-\(status)")
    try await expect(.api(status)) { _ = try await api.state() }
}
try await mode("edge"); try await expect(.edgeDenied) { _ = try await api.state() }
try await mode("redirect"); try await expect(.redirect) { _ = try await api.media() }
try await mode("oversized"); try await expect(.responseTooLarge) { _ = try await api.media() }
// A failed descriptor refresh revokes the previous advertisement.
try await mode("normal")
let afterFailure = try await api.offer(syntheticOffer); try await api.delete(afterFailure.session_id)
_ = try await api.media()
try await mode("negotiating"); try await expect(.negotiationInProgress) { _ = try await api.offer(syntheticOffer) }
try await mode("bad-answer"); try await expect(.invalidSDP) { _ = try await api.offer(syntheticOffer) }
try await mode("normal")
let answer = try await api.offer(syntheticOffer)
_ = try await api.keepalive(answer.session_id)
try await api.delete(answer.session_id) // Idempotent 404 is success.
// Renewable age policy needs a current explicit capability, offer header and matching answer.
try await mode("continuity"); _ = try await api.media()
let renewable = try await api.offer(syntheticOffer); precondition(renewable.renewable)
_ = try await api.keepalive(renewable.session_id); try await api.delete(renewable.session_id)
try await mode("legacy"); _ = try await api.media()
let rolledBack = try await api.offer(syntheticOffer); precondition(!rolledBack.renewable); try await api.delete(rolledBack.session_id)
try await mode("continuity"); _ = try await api.media()
try await mode("http-503"); try await expect(.api(503)) { _ = try await api.media() }
try await mode("normal")
let revoked = try await api.offer(syntheticOffer); precondition(!revoked.renewable); try await api.delete(revoked.session_id)
try await mode("unsolicited"); _ = try await api.media()
let unsolicited = try await api.offer(syntheticOffer); precondition(!unsolicited.renewable); try await api.delete(unsolicited.session_id)
try await mode("cancel")
let started = ProcessInfo.processInfo.systemUptime
let pending = Task { try await api.state() }
try await Task.sleep(for: .milliseconds(100)); pending.cancel()
_ = await pending.result
precondition(ProcessInfo.processInfo.systemUptime - started < 1)
print("PASS direct API: app identity/auth, descriptor-gated offer-only canonical client/continuity headers, negotiated renewable confirmation and revocation, legacy/disabled/failed-refresh revocation, exact offer body, pending-negotiation conflict, fragmented JSON, null state, HTTP errors, edge distinction, redirect refusal, bounds, invalid-answer DELETE, keepalive, idempotent DELETE, cancellation")
