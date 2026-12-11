/// USB access rules that let nt-flash reach the NT's bootloaders on Linux.
///
/// nt-flash opens both bootloader stages through their `/dev/hidraw*` nodes,
/// which are root-only by default. Rules that match `SUBSYSTEM=="usb"` set the
/// mode of the USB device node instead and never reach `hidraw`, so they must
/// match the `hidraw` node by its USB parent's IDs.
abstract final class LinuxUdevRules {
  static const path = '/etc/udev/rules.d/99-disting-nt.rules';

  static const content = '''
# udev rules for Disting NT firmware update
# nt-flash reaches both bootloader stages through /dev/hidraw*.
# NXP ROM bootloader (SDP mode) - used during initial connection
KERNEL=="hidraw*", ATTRS{idVendor}=="1fc9", ATTRS{idProduct}=="0135", MODE="0666"
# NXP flashloader (bootloader running) - used during firmware flash
KERNEL=="hidraw*", ATTRS{idVendor}=="15a2", ATTRS{idProduct}=="0073", MODE="0666"
''';

  static final _hidrawRule = RegExp(
    r'^\s*KERNEL=="hidraw\*",\s*ATTRS\{idVendor\}=="([0-9a-f]{4})",\s*'
    r'ATTRS\{idProduct\}=="([0-9a-f]{4})"',
    multiLine: true,
    caseSensitive: false,
  );

  /// Whether [installed] grants hidraw access to both bootloader stages.
  /// Rules written by older NT Helper releases match only `SUBSYSTEM=="usb"`
  /// and need replacing.
  static bool covers(String installed) {
    final ids = _hidrawRule
        .allMatches(installed)
        .map((m) => '${m[1]!.toLowerCase()}:${m[2]!.toLowerCase()}')
        .toSet();
    return ids.contains('1fc9:0135') && ids.contains('15a2:0073');
  }
}
