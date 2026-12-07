#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .restore-check/bin
ROOT="$PWD"
run_offline() { /usr/bin/sandbox-exec -f "$ROOT/scripts/offline.sb" "$@"; }
# SwiftPM cannot nest its manifest sandbox inside the external network sandbox.
# Disable only the inner sandbox; every build still inherits offline.sb.
cat >.restore-check/bin/swift <<'WRAPPER'
#!/bin/bash
set -euo pipefail
command="$1"; shift
exec /usr/bin/xcrun swift "$command" --disable-sandbox -Xswiftc -disable-sandbox "$@"
WRAPPER
chmod 700 .restore-check/bin/swift
export PATH="$ROOT/.restore-check/bin:$PATH"
run_offline python3 -c 'import socket; s=socket.socket();s.settimeout(2);r=s.connect_ex(("1.1.1.1",443));assert r!=0;print("External network denied, errno",r)'
run_offline swift test --package-path iOS --scratch-path "$ROOT/.restore-check/iOSCore" >.restore-check/iOSCore.log 2>&1
run_offline xcodebuild -IDEPackageSupportDisableManifestSandbox=1 -IDEPackageSupportDisablePluginExecutionSandbox=1 -project iOS/TE0950Vision.xcodeproj -scheme TE0950Vision -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath "$ROOT/.restore-check/iOSSimulator" -clonedSourcePackagesDirPath "$ROOT/SourcePackages" -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates 'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' CODE_SIGNING_ALLOWED=NO build >.restore-check/iOSSimulator.log 2>&1
(cd macOS; run_offline bash script/build_and_run.sh --build-only >"$ROOT/.restore-check/MacBuild.log" 2>&1)
(cd macOS; run_offline bash script/test.sh >"$ROOT/.restore-check/MacTests.log" 2>&1)
printf '%s\n' 'PASS: offline iPhone core tests, native Simulator compile, Mac app build and loopback fixture tests'
