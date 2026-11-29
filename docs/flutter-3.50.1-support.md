# Flutter 3.50.1: toolchain and platform support

Reviewed **2026-11-29 UTC**, from clean `origin/main` `5071b2ec`.
This is a patch SDK upgrade and support audit, not a diagnosis or fix of
Dave Harrow's reported macOS startup crash. No release is authorized here.

## Exact toolchain

Live `fvm releases --channel stable` and the official [release metadata][metadata]
agree: stable **3.50.1**, released **2026-11-20**, framework
`ae9b586f34a8443573f82ef57c3bf914a908cbf7`, engine
`4d35714800b9266b6693a58e1225ecd7e9e45ed7`, bundled **Dart 3.14.0**.
The metadata's `current_release.stable` matches both macOS archive architectures.
The [3.50.1 hotfix notes][hotfix] do not establish a fix for this startup report.

| Setting | Before | After |
| --- | --- | --- |
| FVM | 4.3.2 | 4.3.2 |
| Host global Flutter / Dart | 3.50.0 / 3.14.0 | 3.50.1 / 3.14.0 |
| This branch's `.fvmrc` / Dart | 3.50.0 / 3.14.0 | 3.50.1 / 3.14.0 |
| CI and all seven distribution jobs | 3.50.0 stable | 3.50.1 stable |

Ran `fvm install 3.50.1`, `fvm global 3.50.1`, and
`fvm use 3.50.1 --skip-pub-get`. Shell `flutter` and `dart` resolve through
`$HOME/fvm/default/bin` to `$HOME/fvm/versions/3.50.1/bin`; the project SDK
symlink resolves to that same SDK. Direct bundled Dart reports 3.14.0 too.
No separate Dart install, PATH/dotfile edit, or unrelated toolchain install.
The canonical checkout's project pin and user edits were deliberately untouched.

The existing pubspec floors (`Flutter >=3.50.0`, `Dart >=3.14.0 <4.0.0`) still
suffice; no dependency/lockfile change or source migration is required.
`dart fix --dry-run` reported **Nothing to fix**. The earlier
[3.50.0 migration review](flutter-3.50-upgrade.md) is a historical record.

## Framework support versus this application's binaries

The official [supported-platforms page][support] says **“As of Flutter 3.50”**
and **“Unless stated otherwise, the documentation on this site reflects Flutter
3.50. Page last updated on 2026-11-11.”** This is a rolling, release-family
matrix, not a patch-version-specific 3.50.1 certification. Its
[immutable source snapshot][support-snapshot] records the quoted ranges below.
Cross-check with the [3.50 release notes][release] and exact SDK sources.
“Supported” is not the same as “CI-tested”, and an app/plugin can require more.

| Platform | Official Flutter 3.50 supported runtime / architectures | Project and inspected package |
| --- | --- | --- |
| Android | **API 24–37**; x64, Arm32, Arm64 | `flutter.minSdkVersion` resolves to **24** (Android 7.0); compile/target **36**. Built debug APK confirms min 24, target 36, arm64-v8a / armeabi-v7a / x86_64. |
| iOS | **15–27**, Arm64 | Main Runner/Podfile **15.6**; experimental configurations **16.0**. Inspected plugin manifests do not exceed 15.6; exact SDK native-assets target is 15. No new IPA/framework inspection or device validation: packaged effective floor remains unverified. |
| macOS | **Monterey 12–Golden Gate 27**, x64 / Arm64 | Runner, Podfile and built app plist say **12.0**, but packaged `objective_c` and `sqlite3` frameworks have **minos 13.0**. Treat these builds as requiring **macOS 13+**, not as verified macOS-12-compatible. Debug is Arm64; release is universal x86_64 + Arm64. |
| Linux | **Debian 10–13**, **Ubuntu 20.04–24.04 LTS**; x64 / Arm64 | Release workflow packages **x64**. GTK3, ALSA and GStreamer/native dependencies can raise requirements. No new Linux binary built here; its exact glibc / GLIBCXX symbol floor is **not verified**. The Flutter distro matrix is not a universal glibc guarantee. |
| Windows | **10, 11**, x64 / Arm64 | Release workflow/installer ship **x64** (`x64compatible`), not native Arm64. Legacy manifest entries for Windows 7/8/8.1 do not establish support. No new PE/DLL inspection or Windows runtime validation. |

Official CI-tested rows: Android 24–37; iOS 18 and 26; Windows 10;
macOS 15 and 26; Debian 12; Ubuntu 22.04 LTS. Intel macOS support is being
phased out: the page states macOS 26 is the last Intel release, while 27 requires
Apple Silicon. Do not read the matrix as promising Intel support on macOS 27.

### Native macOS floor discrepancy and startup triage

Both debug and release app executables, App.framework and FlutterMacOS.framework
have `minos 12.0`. Both native assets have `minos 13.0`, on every packaged slice.
Hook input JSON independently reports `macos.target_version: 13`.
The SDK [native-assets implementation][macos-native] hard-codes
`const targetMacOSVersion = 13`; **3.50.0 has the same constant**.
Existing canonical build artifacts dated November 14–15 also show this mismatch
(read-only inspection; provenance is not a claim about a published download).
Thus it predates this patch; raising Runner's target or claiming 12 support
without native-asset changes would not diagnose Dave's report.

A macOS-12 machine loading a native asset built for 13 is a plausible compatibility
concern. We do not know Dave's macOS version, Intel/Apple Silicon architecture,
exact app build/download source, or crash exception/dyld backtrace. Request those
and the macOS `.ips`/DiagnosticReports crash log before attributing the failure
to OS support, native loading, signing, or Flutter. No app was launched/restarted
for this audit; MIDI/hardware, signing/security settings and OS targets are unchanged.

## Build hosts and Android compatibility

Runtime floors above are **not build-host requirements**. Official setup guides
([macOS][macos-setup], [iOS][ios-setup], [Android][android-setup],
[Linux][linux-setup], [Windows][windows-setup]) are rolling documents:

- iOS/macOS builds need a macOS host and Xcode; current guides recommend latest
  Xcode and CocoaPods for pod-based plugins. Exact SDK tooling requires Xcode 15,
  recommends 16; that validator minimum alone does not satisfy every plugin or
  App Store requirement. Verified host: macOS **26.6.2 Arm64**, **Xcode 27.2**,
  **CocoaPods 1.17.0**. SwiftPM plugin integration built successfully; its existing
  non-standard Podfile warning does not justify an unrelated CocoaPods migration.
- Android: unchanged **Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20**, matching the
  exact SDK template constants. Official [AGP 9.3 compatibility][agp] requires
  Gradle **9.5.0**, Build Tools **36.0.0**, JDK **17+**, supports API through **37**,
  and defaults to NDK **28.2.13676358**. [Kotlin's compatibility table][kotlin]
  supports KGP 2.4.20 with Gradle 7.6.3–9.7.0 and AGP 8.5.2–9.3.1.
  [Gradle 9.5][gradle] supports runtime JVM 17–26. Local JBR **21.0.10** and CI
  **JDK 21** are compatible; Java/Kotlin bytecode targets remain 17. Existing UVC
  library AGP 8 / NDK 27 build remains separate. Temporary built-in-Kotlin/DSL
  opt-outs and upstream deprecation warnings remain visible and unchanged.
- Linux desktop builds require a Linux host with clang, CMake, Ninja, pkg-config,
  GTK3 and libstdc++ development packages; app-specific native libraries also
  matter. A ZIP built on a newer host may need newer glibc/GLIBCXX than the
  framework matrix suggests. On each actual release bundle inspect **all ELF
  files** with `readelf --version-info`/`objdump -T`, resolve `ldd` dependencies,
  and test the oldest claimed distro. No numeric packaged glibc floor is asserted.
- Windows builds require Windows and Visual Studio's **Desktop development with
  C++** workload plus Windows SDK (not VS Code). Neither a modern build host nor
  the installer architecture setting proves an older runtime works.

## Verification on this upgrade

- `fvm flutter pub get`; `fvm dart run build_runner build --delete-conflicting-outputs`:
  passed (runner warns the obsolete deletion flag is ignored).
- Restored only our automatic analyzer exclusions and whitespace-only tracked
  Freezed output churn. No dependency changes, suppressions, skips or weakened tests.
- `fvm dart fix --dry-run`: nothing to fix. No Dart edits to format.
- `fvm flutter analyze --no-pub`: zero issues, including after cleanup.
- `fvm flutter test --no-pub --reporter expanded`: **4,968 passed**, one existing
  hardware opt-in skip, no failures; full default suite, including startup tests.
- `fvm flutter build macos --debug --no-pub`: blocked at signing by local
  **errSecInternalComponent**. Unsigned debug and release then **passed** using
  temporary `XCODE_XCCONFIG_FILE` settings `CODE_SIGNING_ALLOWED=NO`,
  `CODE_SIGNING_REQUIRED=NO`, `CODE_SIGN_IDENTITY=`. Release size **109.5 MB**.
  This verifies compilation/linking/packaging, **not Developer ID signing,
  notarization or startup on Dave's machine**. No security/keychain edits.
- `fvm flutter build apk --debug`: passed with existing local UVC AAR;
  `apksigner verify` and `zipalign -c -P 16 4`: passed. No install or production keys.
- `python3 -m unittest discover -s scripts -p 'test_*.py' -v`: **62 passed**.
- `actionlint .github/workflows/ci.yml .github/workflows/tag-build.yml` and
  `git diff --check`: passed. Only workflow Flutter pins changed; triggers,
  permissions, jobs, required aggregate, signing and distribution remain intact.
- Linux, Windows and iOS binary/runtime checks and production signing are not run.
  Exact-head GitHub CI results are recorded in the PR, not inferred from local tests.

Full source quotes, retrieval hashes and inspection evidence are stored in
Substrate artifact **`634958a4-863e-40e7-9abe-7917c8baab98`**
(`nt-helper-flutter-3.50.1-platform-support-2026-11-29.md`), with complete
31,270-character readback verified against the submitted content.
No merge, tag, release, store promotion, firmware command or active-app restart
is part of this work.

[metadata]: https://storage.googleapis.com/flutter_infra_release/releases/releases_macos.json
[hotfix]: https://github.com/flutter/flutter/blob/ae9b586f34a8443573f82ef57c3bf914a908cbf7/CHANGELOG.md#3501
[support]: https://docs.flutter.dev/reference/supported-platforms
[support-snapshot]: https://github.com/flutter/website/blob/080d98a0314d1ea7de80d9d9f577a4b6feb08f2e/sites/docs/src/content/reference/supported-platforms.md
[release]: https://docs.flutter.dev/release/release-notes/release-notes-3.50.0
[macos-native]: https://github.com/flutter/flutter/blob/ae9b586f34a8443573f82ef57c3bf914a908cbf7/packages/flutter_tools/lib/src/isolated/native_assets/macos/native_assets.dart#L13-L14
[macos-setup]: https://docs.flutter.dev/platform-integration/macos/setup
[ios-setup]: https://docs.flutter.dev/platform-integration/ios/setup
[android-setup]: https://docs.flutter.dev/platform-integration/android/setup
[linux-setup]: https://docs.flutter.dev/platform-integration/linux/setup
[windows-setup]: https://docs.flutter.dev/platform-integration/windows/setup
[agp]: https://developer.android.com/build/releases/agp-9-3-0-release-notes
[kotlin]: https://kotlinlang.org/docs/gradle-configure-project.html
[gradle]: https://docs.gradle.org/9.5.0/userguide/compatibility.html
