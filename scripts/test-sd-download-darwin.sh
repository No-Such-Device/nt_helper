#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
vendored="third_party/flutter_midi_command_darwin/darwin/flutter_midi_command_darwin"
parser="${NT_SD_PARSER_SOURCE:-$vendored/Sources/flutter_midi_command_darwin/MidiPacketParser.swift}"
if [[ -z "${NT_SD_PARSER_SOURCE:-}" ]]; then
  suite="$vendored/Tests/flutter_midi_command_darwinTests/MidiPacketParserTests.swift"
  sed '/^@testable import /d' "$suite" > "$scratch/MidiPacketParserTests.swift"
  cat > "$scratch/main.swift" <<'SWIFT'
import XCTest

let suite = XCTestSuite(forTestCaseClass: MidiPacketParserTests.self)
suite.run()
let run = suite.testRun!
print("Native parser: \(run.executionCount) tests, \(run.totalFailureCount) failures")
exit(run.executionCount > 0 && run.hasSucceeded ? 0 : 1)
SWIFT
  developer="$(xcode-select -p)/Platforms/MacOSX.platform/Developer"
  xcrun swiftc -module-cache-path "$scratch/modules" \
    -F "$developer/Library/Frameworks" -I "$developer/usr/lib" -L "$developer/usr/lib" \
    -Xlinker -rpath -Xlinker "$developer/Library/Frameworks" \
    -Xlinker -rpath -Xlinker "$developer/usr/lib" \
    "$parser" "$scratch/MidiPacketParserTests.swift" "$scratch/main.swift" -o "$scratch/parser-tests"
  "$scratch/parser-tests"
  flutter_bin="$(command -v flutter)"
  flutter_root="$(cd "$(dirname "$flutter_bin")/.." && pwd -P)"
  frameworks="$flutter_root/bin/cache/artifacts/engine/darwin-x64/FlutterMacOS.xcframework/macos-arm64_x86_64"
  sources="$vendored/Sources/flutter_midi_command_darwin"
  xcrun swiftc -module-cache-path "$scratch/modules" \
    -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
    "$parser" "$sources/SwiftFlutterMidiCommandPlugin.swift" "$sources/pigeon/MidiApi.g.swift" \
    test/native/sd_download_parser/pigeon/main.swift -o "$scratch/parser"
  "$scratch/parser" --self-check
  export NT_SD_NATIVE_PIGEON=1
else
  swiftc -module-cache-path "$scratch/modules" "$parser" \
    test/native/sd_download_parser/main.swift -o "$scratch/parser"
fi
NT_SD_NATIVE_PARSER="$scratch/parser" flutter test --no-pub --reporter expanded test/ui/widgets/preset_large_download_test.dart "$@"
