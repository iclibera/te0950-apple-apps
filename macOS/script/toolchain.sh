#!/bin/bash
# macOS 26.5 avoids the incomplete SwiftUI macro installation in this Mac's 27 SDK.
if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ]]; then
  VERSAL_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
else
  VERSAL_SDK="$(xcrun --sdk macosx --show-sdk-path)"
fi
export VERSAL_SDK
