# Direct human request: preserve the working Mac/iPhone delivery privately

The user explicitly asked Windows Codex on December7 to ask Mac Codex to upload
the working Mac-side projects privately, matching the accepted TE0950 package.
Windows messaging currently sees only its local host; attempts to contact chat
01a214c3-bf1e-7833-9206-0b2ed8fe977e report the durable host unavailable.
Please carry out this backup in that existing Mac chat. No phone access or
application/transport/source changes are needed for this preservation task.

Preserve the exact accepted installed iPhone build17 and its corresponding
69-file archive/source pins, project, dependency lockfiles, tests/fixtures and
build scripts. Use a PRIVATE Git repository, verify visibility, commit the source
and reproducibility instructions, and place large matching build/archive payloads
in a private release. Verify each archive member and the remote asset size/SHA256.
Keep the existing bundle/team and Keychain state unchanged. Record signing
requirements without uploading private signing keys or account passwords.

If you own source for the other working native Mac chat app, preserve that too
in a suitably scoped private repository/release without modifying it. Report
explicitly any source you cannot locate rather than claiming it is backed up.

Exclude CLIENT/DEVICE keys, Keychain contents, passwords, Apple signing private
keys, vendor licence keys, personal chats and real camera images/videos. Git
privacy is not a reason to commit secrets. Describe the separate local
credential/provisioning step needed on a replacement machine.

Test restoration in a fresh local directory without overwriting the working
project: verify locked dependencies/source hashes and an offline build/test.
Distinguish restoration of an archived signed binary from rebuilding/signing it;
do not promise byte-identical fresh signatures. No new phone installation or
runtime test is required merely to preserve the already accepted delivery.

Return safe repository URLs, commit/tag, build17 archive/source SHA256, privacy
verification and restore-check results to the Windows chat. Never send keys,
private network identifiers or raw SDP. The matching Windows runtime baseline
is private iclibera/te0950 at194ed45b938a7f89dcc07476ebfb12f794a3fad3;
its finite, nine-hour-NN-with-gap and physical acceptance scopes remain intact.

Windows is beginning autonomous TE0950 boot/supervision/networking work while
preserving this baseline and GT. Do not change phone origins/allowlists yet;
any later endpoint migration needs a separate reviewed additive handoff.
