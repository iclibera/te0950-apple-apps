# Private TE0950 Apple app baseline

This repository preserves the accepted iPhone TE0950 Vision **1.0 build 17** and the separate native macOS **Versal Chat** delivery. `iOS/` and `macOS/` are exact source-archive members, including their historical README files. `pins/source-members.json` seals every file. The iPhone snapshot includes all 69 original build pins plus its original README. Do not regenerate the Xcode project when restoring this baseline.

The private release `accepted-build17-20261207` contains the original signed device/source ZIPs, the original Mac app/source ZIPs, and the pinned offline WebRTC cache. Binary ZIP hashes preserve the already accepted binaries; rebuilding creates new products and does not promise byte-identical signatures. No phone installation or new board test is part of preservation.

Verified on 7 December 2026 from a fresh remote clone and release download: all 98 original source members and all 576 regular-file/symlink archive members match their pins; all five server asset sizes and SHA256 digests match. Original downloaded iPhone and Mac app signatures verify strictly without re-signing. The offline restore runner passed 69 iPhone core tests, complete native iPhone Simulator compilation, a Mac app build and all 16 Mac tests. External connections were denied by the test policy; loopback fixtures were allowed. Receipts are under `verification/`. The working apps and credentials remained unchanged.

Windows Codex independently downloaded and verified the private repository and every release asset/member, checked the 98 source Git blobs, and scanned the decompressed contents against the existing CLIENT/DEVICE key bytes without exposing them. Its safe receipt is `verification/windows-independent-review.json`.

## Restore

Authenticate GitHub locally using your own account; never put tokens in commands or URLs. Clone this PRIVATE repository into an empty directory. Download all release assets using `gh release download accepted-build17-20261207 --repo iclibera/te0950-apple-apps --dir payloads`. Verify repository visibility first: `gh repo view iclibera/te0950-apple-apps --json visibility` must say PRIVATE.

Run `python3 scripts/verify_backup.py payloads`. It verifies source pins, every archive member, and release asset sizes/SHA256. Extract the offline cache with `tar -xzf payloads/build17-offline-webrtc-cache.tar.gz -C .`, then run `python3 scripts/prepare_cache.py SourcePackages`. This verifies every cache file before rebasing its single portable workspace-state path. The exact WebRTC 158.0.0 revision and upstream binary checksum are in `pins/dependency.json`; no automatic package updates are allowed.

Run `bash scripts/offline_checks.sh`. It uses a network-restricted sandbox allowing only loopback fixtures, proves an external connection is denied, builds/tests the portable iPhone core, compiles the native iPhone app for Simulator with the locked dependency cache, and builds/tests the Mac app in this fresh directory. It does not launch either working app or install on a phone. Generated products and local logs stay under `.restore-check/`.

Prerequisites are Apple Silicon macOS, Xcode 27.2 (27B52) with the iOS Simulator SDK, Swift, Python 3 and the matching macOS SDK. The Mac script prefers installed macOS 26.5 to avoid this machine's incomplete macOS 27 SwiftUI macro installation. Apple SDKs/toolchains are separately installed from Apple and are not redistributed here. Source dependencies are bundled in the private release; Python mock WebRTC integration additionally needs the packages pinned in `iOS/Mock/webrtc-requirements.lock`, which are not required by the standard offline restore check.

## Signed binary versus new signing

Preserve and verify the original signed ZIPs before extracting them into a clean directory with `ditto --norsrc --noextattr -x -k`. Run `codesign --verify --deep --strict` on the extracted app. Existing iPhone provisioning has an expiry and permitted devices; its presence is not a promise of future installation. A fresh physical-device build needs the existing bundle identifier `uk.private.TE0950Vision`, the authorized development team, local Apple account setup and valid signing/provisioning. Recreating signatures requires a separately provisioned signing identity; no private key, password, Keychain export or account session is backed up here. Versal Chat's archived app is ad-hoc signed, not notarized or Developer ID distribution qualified.

## Credentials and user data

On a replacement machine/phone, obtain the existing CLIENT key through the owner's separate secure provisioning process and enter it directly in the app's connection settings so it is saved in that device's Keychain. Do not recover it from this repository, paste it into chat, or add it to URLs, source, logs or fixtures. DEVICE keys remain separately provisioned on their authorized devices. Mac personal chats, drafts/outbox, Application Support, UserDefaults and all Keychain contents are excluded. Restoring source/binaries does not restore those credentials or personal conversations.

The accepted discovery/transport policy is unchanged. Current physical cellular acceptance uses public HTTPS JPEG with Tailscale disconnected on the phone; direct cellular H264 is not qualified. Physical cellular playback was tested for 31 minutes. Nine-hour detection history has an explicit 307.579454-second state/media monitoring gap. See `docs/accepted-delivery-current.md`; those scopes remain separate from restore/build checks. The matching private Windows baseline is `iclibera/te0950` at `194ed45b938a7f89dcc07476ebfb12f794a3fad3`.

The backup includes synthetic MOCK images only, public app icons and required signed binary resources. It excludes real camera scenes/videos, CLIENT/DEVICE secrets, signing private keys, vendor licence keys, personal chats and private runtime diagnostics. The live board, network owners, phone profiles and working Mac app were not changed.
