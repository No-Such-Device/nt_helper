/// The released Channel Group values, each selecting one eight-channel block.
enum Ntx8cvChannelGroup {
  channels1To8(0, '1–8'),
  channels9To16(1, '9–16'),
  channels17To24(2, '17–24'),
  channels25To32(3, '25–32'),
  channels33To40(4, '33–40'),
  channels41To48(5, '41–48'),
  channels49To56(6, '49–56'),
  channels57To64(7, '57–64');

  const Ntx8cvChannelGroup(this.value, this.label);

  final int value;
  final String label;

  int get firstChannel => value * 8 + 1;

  bool hasEnabledChannels(BigInt mask) =>
      (mask & (BigInt.from(0xff) << (firstChannel - 1))) != BigInt.zero;

  static Ntx8cvChannelGroup? fromValue(int value) {
    for (final group in values) {
      if (group.value == value) return group;
    }
    return null;
  }
}
