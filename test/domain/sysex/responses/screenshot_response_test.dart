import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/responses/screenshot_response.dart';

const int _frameSize = ScreenshotResponse.width * ScreenshotResponse.height;

Uint8List _rle(List<int> runs) => Uint8List.fromList([1, ...runs]);

List<int> _longRun(int value, int length) {
  assert(length >= 8 && length <= 135);
  return [0x70 | value, length - 8];
}

void main() {
  group('ScreenshotResponse.decodePixels', () {
    test('format 0 starts pixel data after the format byte', () {
      final payload = Uint8List(_frameSize + 1);
      payload[0] = 0;
      for (var i = 0; i < _frameSize; i++) {
        payload[i + 1] = (i * 7) & 0x0F;
      }

      final pixels = ScreenshotResponse.decodePixels(payload);

      expect(pixels, hasLength(_frameSize));
      expect(pixels, payload.sublist(1));
    });

    test('format 0 does not treat the format byte as pixel 0', () {
      final payload = Uint8List(_frameSize + 1);
      payload[0] = 0;
      payload[1] = 9;
      payload[2] = 4;

      final pixels = ScreenshotResponse.decodePixels(payload);

      expect(pixels[0], 9);
      expect(pixels[1], 4);
      expect(pixels[_frameSize - 1], 0);
    });

    test('decodes short runs from the high nibble', () {
      final pixels = ScreenshotResponse.decodePixels(
        _rle([0x05, 0x1A, 0x6F, 0x03]),
      );

      expect(pixels.sublist(0, 11), [5, 10, 10, 15, 15, 15, 15, 15, 15, 15, 3]);
      expect(pixels.skip(11).every((pixel) => pixel == 0), isTrue);
    });

    test('0x6F is the longest short run and 0x70 starts a long run', () {
      final short = ScreenshotResponse.decodePixels(_rle([0x6F, 0x01]));
      expect(short.sublist(0, 8), [15, 15, 15, 15, 15, 15, 15, 1]);

      final long = ScreenshotResponse.decodePixels(_rle([0x70, 0x00, 0x01]));
      expect(long.sublist(0, 9), [0, 0, 0, 0, 0, 0, 0, 0, 1]);
    });

    test('decodes long runs of 8 and 135 pixels', () {
      final pixels = ScreenshotResponse.decodePixels(
        _rle([0x7C, 0x00, 0x7B, 0x7F, 0x02]),
      );

      expect(pixels.sublist(0, 8), List<int>.filled(8, 12));
      expect(pixels.sublist(8, 143), List<int>.filled(135, 11));
      expect(pixels[143], 2);
      expect(pixels[144], 0);
    });

    test('any first byte at or above 0x70 reads a length byte', () {
      final pixels = ScreenshotResponse.decodePixels(_rle([0xF3, 0x02, 0x04]));

      expect(pixels.sublist(0, 10), List<int>.filled(10, 3));
      expect(pixels[10], 4);
    });

    test('a full frame decodes to exactly 16,384 pixels', () {
      final expected = <int>[];
      final runs = <int>[];
      var value = 0;
      while (expected.length < _frameSize) {
        final remaining = _frameSize - expected.length;
        final length = remaining < 135 ? remaining : 135;
        if (length >= 8) {
          runs.addAll(_longRun(value, length));
        } else {
          runs.add(((length - 1) << 4) | value);
        }
        expected.addAll(List<int>.filled(length, value));
        value = (value + 1) & 0x0F;
      }

      final pixels = ScreenshotResponse.decodePixels(_rle(runs));

      expect(pixels, hasLength(_frameSize));
      expect(pixels, expected);
    });

    test('a long run missing its length byte does not throw', () {
      late Uint8List pixels;
      expect(
        () => pixels = ScreenshotResponse.decodePixels(_rle([0x02, 0x75])),
        returnsNormally,
      );

      expect(pixels, hasLength(_frameSize));
      expect(pixels[0], 2);
      expect(pixels.skip(1).every((pixel) => pixel == 0), isTrue);
    });

    test('runs that overshoot the frame are clipped', () {
      final runs = <int>[];
      for (var i = 0; i < _frameSize ~/ 135 + 2; i++) {
        runs.addAll(_longRun(7, 135));
      }

      final pixels = ScreenshotResponse.decodePixels(_rle(runs));

      expect(pixels, hasLength(_frameSize));
      expect(pixels.every((pixel) => pixel == 7), isTrue);
    });

    test('an empty payload returns an all-zero frame', () {
      final pixels = ScreenshotResponse.decodePixels(Uint8List(0));

      expect(pixels, hasLength(_frameSize));
      expect(pixels.every((pixel) => pixel == 0), isTrue);
    });

    test('a format byte with no pixel data returns an all-zero frame', () {
      for (final format in [0, 1]) {
        final pixels = ScreenshotResponse.decodePixels(
          Uint8List.fromList([format]),
        );

        expect(pixels, hasLength(_frameSize), reason: 'format $format');
        expect(
          pixels.every((pixel) => pixel == 0),
          isTrue,
          reason: 'format $format',
        );
      }
    });

    test('a short format 0 payload fills what it has and leaves zeros', () {
      final pixels = ScreenshotResponse.decodePixels(
        Uint8List.fromList([0, 3, 6, 9]),
      );

      expect(pixels, hasLength(_frameSize));
      expect(pixels.sublist(0, 3), [3, 6, 9]);
      expect(pixels.skip(3).every((pixel) => pixel == 0), isTrue);
    });

    test('a long format 0 payload is clipped to one frame', () {
      final payload = Uint8List(_frameSize + 101)
        ..fillRange(1, _frameSize + 1, 5);
      payload.fillRange(_frameSize + 1, payload.length, 12);

      final pixels = ScreenshotResponse.decodePixels(payload);

      expect(pixels, hasLength(_frameSize));
      expect(pixels.every((pixel) => pixel == 5), isTrue);
    });

    test('unknown format bytes decode as one byte per pixel, as the upstream '
        'tool does, because older firmware may not send 0 there', () {
      for (final format in [2, 0x0F, 0x7F]) {
        final payload = Uint8List(_frameSize + 1);
        payload[0] = format;
        for (var i = 0; i < _frameSize; i++) {
          payload[i + 1] = (i * 3) & 0x0F;
        }

        final pixels = ScreenshotResponse.decodePixels(payload);

        expect(pixels, payload.sublist(1), reason: 'format $format');
      }
    });
  });

  test('an RLE frame and the equivalent plain frame give the same PNG', () {
    final plain = Uint8List(_frameSize + 1);
    final runs = <int>[];
    var written = 0;
    var value = 0;
    while (written < _frameSize) {
      final remaining = _frameSize - written;
      final length = remaining < 37 ? remaining : 37;
      runs.addAll(_longRun(value, length));
      plain.fillRange(written + 1, written + 1 + length, value);
      written += length;
      value = (value + 3) & 0x0F;
    }

    final fromRle = ScreenshotResponse(_rle(runs)).parse();
    final fromPlain = ScreenshotResponse(plain).parse();

    expect(fromRle, isNotEmpty);
    expect(fromRle, fromPlain);
  });
}
