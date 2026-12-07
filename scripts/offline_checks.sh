#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .restore-check
ROOT="$PWD"
run_offline() { /usr/bin/sandbox-exec -f "$ROOT/scripts/offline.sb" "$@"; }
run_offline python3 -c 'import socket; s=socket.socket();s.settimeout(2);r=s.connect_ex(("1.1.1.1",443));assert r!=0;print("External network denied, errno",r)'
run_offline swift test --package-path iOS --scratch-path "$ROOT/.restore-check/iOSCore" >.restore-check/iOSCore.log 2>&1
run_offline xcodebuild -project iOS/TE0950Vision.xcodeproj -scheme TE0950Vision -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath "$ROOT/.restore-check/iOSSimulator" -clonedSourcePackagesDirPath "$ROOT/SourcePackages" -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates CODE_SIGNING_ALLOWED=NO build >.restore-check/iOSSimulator.log 2>&1
(cd macOS; run_offline bash script/build_and_run.sh --build-only >"$ROOT/.restore-check/MacBuild.log" 2>&1)
(cd macOS; run_offline bash script/test.sh >"$ROOT/.restore-check/MacTests.log" 2>&1)
printf '%s\n' 'PASS: offline iPhone core tests, native Simulator compile, Mac app build and loopback fixture tests'
