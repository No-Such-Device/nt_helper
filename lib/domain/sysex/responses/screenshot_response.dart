import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:nt_helper/domain/sysex/responses/sysex_response.dart';

class ScreenshotResponse extends SysexResponse {
  ScreenshotResponse(super.data);

  static const int width = 256;
  static const int height = 64;

  static const int _formatRunLengthEncoded = 1;

  /// Returns one 4-bit value per pixel, row-major. The payload begins with a
  /// format byte: 1 is run-length encoded, anything else is one pixel per byte.
  ///
  /// Each run starts with a byte whose low nibble is the pixel value. Below
  /// 0x70 its high nibble is the run length minus 1; otherwise the next byte
  /// is the run length minus 8.
  static Uint8List decodePixels(Uint8List payload) {
    final pixels = Uint8List(width * height);
    if (payload.isEmpty) return pixels;

    if (payload[0] != _formatRunLengthEncoded) {
      final count = min(payload.length - 1, pixels.length);
      pixels.setRange(0, count, payload, 1);
      return pixels;
    }

    var written = 0;
    var offset = 1;
    while (offset < payload.length && written < pixels.length) {
      final run = payload[offset++];
      final int length;
      if (run >= 0x70) {
        if (offset >= payload.length) break;
        length = payload[offset++] + 8;
      } else {
        length = (run >> 4) + 1;
      }
      final end = min(written + length, pixels.length);
      pixels.fillRange(written, end, run & 0x0F);
      written = end;
    }
    return pixels;
  }

  @override
  Uint8List parse() {
    try {
      const int borderWidth = 5; // Border size in pixels
      final pixels = decodePixels(data);

      const int newWidth = width + 2 * borderWidth;
      const int newHeight = height + 2 * borderWidth;

      // Create a new image with the border dimensions
      final img.Image borderedImage = img.Image(
        width: newWidth,
        height: newHeight,
      );

      // Fill the entire image with a border color (e.g., black)
      final img.Color borderColor = img.ColorFloat16.rgb(0, 0, 0); // Black
      for (int y = 0; y < newHeight; y++) {
        for (int x = 0; x < newWidth; x++) {
          borderedImage.setPixel(x, y, borderColor);
        }
      }

      // Create an empty image with specified dimensions
      final img.Image image = img.Image(width: width, height: height);

      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          double v = pixels[y * width + x].toDouble();
          v = pow(
            v * 0.066666666666667,
            0.45,
          ).toDouble(); // Apply gamma correction
          v = pow(v, 0.45).toDouble(); // Apply gamma correction again
          v = v * 255; // Scale to 0–255
          int intensity = v.clamp(0, 255).toInt();
          img.Color color = img.ColorFloat16.rgb(0, intensity, intensity);
          image.setPixel(x, y, color);
        }
      }

      // Copy the original image into the center of the bordered image
      for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
          img.Pixel originalPixel = image.getPixel(x, y);
          borderedImage.setPixel(
            x + borderWidth,
            y + borderWidth,
            originalPixel,
          );
        }
      }

      // Encode the image as PNG
      return Uint8List.fromList(img.encodePng(borderedImage));
    } catch (e) {
      return Uint8List(0); // Return empty on error
    }
  }
}
