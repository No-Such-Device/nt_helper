NT Helper pins this BSD-3-Clause copy of flutter_midi_command_darwin 1.4.0.
The podspec and Swift package use the same source on macOS and iOS.
[Published package](https://pub.dev/packages/flutter_midi_command_darwin/versions/1.4.0)

The local parser forwards successful Disting NT SD download replies as ordered
fragments of up to 4,096 bytes. Ordinary MIDI messages retain their packet
format. Only a received MIDI end-of-exclusive byte completes SysEx. The
package manifest omits the upstream workspace declaration to support the
application's path override.

The parser preserves upstream repair for ordinary SysEx. Download replies
and ambiguous SD headers require a wire terminator. CoreMIDI port closure
also stops queued callbacks from publishing data for the closed connection.
