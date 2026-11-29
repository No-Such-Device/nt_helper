# nt_helper

A cross-platform Flutter application designed for editing presets on the Expert Sleepers Disting NT module. It provides an intuitive interface for managing algorithms, parameters, and mappings on your Disting NT device.

## Core Features

- **Comprehensive Preset Management**: Easily load, save, and create new presets.
- **Detailed Algorithm Editing**: Access and modify all parameters for each algorithm in your preset. Some algorithms feature custom UI views for a more specialized editing experience.
- **Advanced Parameter Mapping**: Configure CV, MIDI (including a CC detection helper), and I2C mappings for dynamic control over your sound.
- **Visual Routing Analysis**: Understand the signal flow within your presets with a clear graphical representation.
- **Performance Mode**: View and interact with all your mapped parameters on a single screen, with real-time updates from MIDI/I2C (CV changes provide offsets and are not currently reflected in real-time on sliders).
- **Specialized Editors**: Benefit from dedicated UI components for certain parameter types, such as an intuitive BPM editor for tempo-related parameters.
- **MCP Server**: Includes a built-in MCP (Model Context Protocol) server (on desktop platforms) for integration with external tools and AI-driven workflows. See the [Model Context Protocol website](https://modelcontextprotocol.io/introduction) for more details on MCP.
- **Offline Data Management**: Synchronize and manage algorithm metadata for offline use or when the Disting NT is not connected. Features incremental sync and improved algorithm rescan UX.
- **Drag & Drop Installation**: Install preset packages by simply dragging and dropping them onto the load dialog (desktop platforms).
- **Cross-Platform**: Runs on Windows, macOS, Linux, iOS, and Android.

## System Requirements

| Platform | Minimum Version |
|----------|-----------------|
| macOS    | 10.15 (Catalina) |
| iOS      | 15.6 |
| Android  | API 24 (7.0 Nougat) |
| Windows  | 10 |
| Linux    | Ubuntu 20.04 LTS+ |

## Getting Started

1.  Download the latest release for your platform from the [GitHub Releases](https://github.com/thorinside/nt_helper/releases) page (or [TestFlight](https://testflight.apple.com/join/BSFFSpd3) for iOS).
2.  Install the application.
3.  Connect your Disting NT to your device via USB.
4.  Launch `nt_helper`, select the MIDI input/output ports for your Disting NT, and connect.

For detailed instructions, troubleshooting, and a full feature list, please refer to the [project website documentation](https://nosuch.dev/nt-helper).

## Startup Diagnostics

If the app does not show a window, nt_helper writes an early startup log that can be shared with the developer:

- **Windows:** `%LOCALAPPDATA%\nt_helper\logs\nt_helper_startup.log`
- **macOS/Linux:** `~/.nt_helper/logs/nt_helper_startup.log`

On Windows, if that file is not created at all, the failure is likely occurring before nt_helper's native entry point runs (for example, a missing system runtime or loader error).

The Disting NT does not need to be connected for the app window to open. After the UI starts, the same log records MIDI device discovery/autoconnect attempts and will say when the saved Disting NT MIDI ports are not visible. In Flutter CLI output, `Lost connection to device` refers to the macOS/Windows app process used by `flutter run`, not to the Disting NT hardware.

## Recent Updates

- **v1.39.0+77**: Added incremental sync and improved algorithm rescan UX
- **Drag & Drop Support**: Preset packages can now be installed via drag-and-drop on desktop platforms
- **MCP Enhancements**: Simplified server implementation, improved connection stability, and added CPU usage monitoring
- **Algorithm Matching**: Added fuzzy category matching for better algorithm discovery
- **Routing Improvements**: Enhanced real-time routing data queries from hardware

## Development toolchain

Use FVM **4.3.2** with the committed `.fvmrc`: **Flutter 3.50.1 stable**, which
bundles **Dart 3.14.0**. CI and release builds use the same Flutter version; do
not install or upgrade Dart separately.

```bash
fvm install
fvm flutter pub get
fvm dart run build_runner build
fvm flutter analyze --no-pub
fvm flutter test --no-pub
fvm flutter build macos --release --no-pub
```

To make this SDK the shell default, run `fvm global 3.50.1` and ensure
`$HOME/fvm/default/bin` precedes other Flutter/Dart SDK directories in `PATH`.
Verify both `flutter --version` and `dart --version` resolve through that FVM
installation. See [current platform support and patch validation](docs/flutter-3.50.1-support.md)
for framework versus packaged OS minima and startup-triage caveats. The
[earlier upgrade review](docs/flutter-3.50-upgrade.md) records dependency
migrations and intentionally held versions.

## Contributing

Contributions, issues, and feature requests are welcome! Please feel free to check the [issues page](https://github.com/thorinside/nt_helper/issues).

## License

This project is open source.

## MCP Tools

The MCP server and in-app chat share one registry of focused tools for safe
preset inspection and editing. Key preset workflows include:

| Tool | Purpose |
|------|---------|
| `show_preset` | Read a compact preset overview |
| `get_preset` | Page through complete current state for backup/export |
| `rename_preset` | Rename and save without changing preset contents |
| `show_slot` / `show_parameter` | Inspect exact slot and parameter state |
| `edit_slot` / `edit_parameter` | Apply focused partial changes |
| `edit_preset` | Deliberately replace the full preset |
| `new` / `save` | Create or persist a preset |

See [docs/mcp-api-guide.md](docs/mcp-api-guide.md) for detailed documentation.
