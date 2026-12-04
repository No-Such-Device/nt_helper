import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_download.dart';
import 'package:nt_helper/domain/sysex/requests/request_file_upload_chunk.dart';

int _unsigned(List<int> bytes) =>
    bytes.fold(0, (value, byte) => (value << 7) | byte);

void main() {
  for (final length in [0, 1, 127, 511, 512]) {
    for (final position in [0, 127, 128, 512, 0xffffffff]) {
      test('upload preserves $length raw bytes at offset $position', () {
        const path = '/samples/file.wav';
        final data = Uint8List.fromList(
          List.generate(length, (index) => index & 0xff),
        );
        final frame = RequestFileUploadChunkMessage(
          sysExId: 2,
          path: path,
          position: position,
          data: data,
          createAlways: position == 0,
        ).encode();
        expect(frame.take(8), [0xf0, 0, 0x21, 0x27, 0x6d, 2, 0x7a, 4]);
        expect(frame.last, 0xf7);
        expect(
          frame.sublist(1, frame.length - 1).every((b) => b < 128),
          isTrue,
        );
        expect(frame.sublist(8, 8 + path.length), path.codeUnits);
        var cursor = 8 + path.length;
        expect(frame[cursor++], 0);
        expect(frame[cursor++], position == 0 ? 1 : 0);
        expect(_unsigned(frame.sublist(cursor, cursor + 10)), position);
        cursor += 10;
        expect(_unsigned(frame.sublist(cursor, cursor + 10)), length);
        cursor += 10;
        final nibbles = frame.sublist(cursor, frame.length - 2);
        expect(nibbles.every((b) => b < 16), isTrue);
        expect([
          for (var i = 0; i < nibbles.length; i += 2)
            (nibbles[i] << 4) | nibbles[i + 1],
        ], data);
        expect(
          frame.sublist(7, frame.length - 1).reduce((a, b) => a + b) & 127,
          0,
        );
        expect(frame.length, 32 + path.length + 2 * length);
      });
    }
  }

  for (final size in [513, 1024]) {
    test('rejects an oversized $size-byte raw upload chunk', () {
      expect(
        () => RequestFileUploadChunkMessage(
          sysExId: 0,
          path: '/a.wav',
          position: 0,
          data: Uint8List(size),
        ).encode(),
        throwsRangeError,
      );
    });
  }

  for (final position in [-1, 0x100000000]) {
    test(
      'rejects unrepresentable upload offset $position instead of wrapping',
      () {
        expect(
          () => RequestFileUploadChunkMessage(
            sysExId: 0,
            path: '/a.wav',
            position: position,
            data: Uint8List(0),
          ).encode(),
          throwsRangeError,
        );
      },
    );
  }

  for (final path in ['/', '/a.wav', '/samples/long file.wav']) {
    test('download is path-only, including for $path', () {
      final frame = RequestFileDownloadMessage(sysExId: 3, path: path).encode();
      expect(frame.take(8), [0xf0, 0, 0x21, 0x27, 0x6d, 3, 0x7a, 2]);
      expect(frame.sublist(8, frame.length - 2), path.codeUnits);
      expect(frame.last, 0xf7);
      expect(
        frame.sublist(7, frame.length - 1).reduce((a, b) => a + b) & 127,
        0,
      );
    });
  }

  test('512 raw bytes are not a 1024-byte wire-frame contract', () {
    final frame = RequestFileUploadChunkMessage(
      sysExId: 0,
      path: '/a.wav',
      position: 0,
      data: Uint8List(512),
    ).encode();
    expect(frame.length, 1062);
    expect(frame.length, greaterThan(1024));
  });
}
