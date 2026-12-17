import 'dart:io';
import 'dart:typed_data';

/// Minimal PWG Raster encoder for 8-bit sRGB and sgray pages.
///
/// Ghostscript's `pwgraster` device is monochrome-only: it always writes
/// 1 bit per pixel with the "Black" colour space, no matter what colour
/// options are given. That is why colour jobs used to print black & white.
///
/// Here we rasterise with Ghostscript's `ppmraw` device and wrap the 8-bit
/// RGB pixels as a standard `srgb_8` PWG Raster stream instead. The printer
/// advertises exactly that type (`pwg-raster-document-type-supported =
/// sgray_8,srgb_8`).
///
/// Android has no Ghostscript, so the platform PDF renderer produces raw
/// pixel files instead. [encodeRawPages] consumes those directly.
class PwgEncoder {
  /// Page header size following the 4-byte "RaS2" sync word.
  static const int _headerSize = 1796;

  /// One "RaS2" sync word, written once at the start of the file.
  static const List<int> syncWord = <int>[0x52, 0x61, 0x53, 0x32];

  /// Encodes PPM (P6) pages, in the given order, into one PWG Raster file.
  ///
  /// Per the PWG Raster spec (5102.4, section 4.1) a file starts with a
  /// single "RaS2" sync word, which is followed by zero or more pages. Each
  /// page is a 1796-byte page header plus its bitmap; later pages have no
  /// sync word of their own.
  static Future<void> encodePpmPages({
    required List<File> pages,
    required int dpi,
    required int pageWidthPt,
    required int pageHeightPt,
    required File output,
  }) async {
    final sink = output.openWrite();
    try {
      // One sync word for the whole file.
      sink.add(syncWord);
      for (final page in pages) {
        final ppm = await PpmImage.read(page);
        sink.add(_buildPageHeader(
          width: ppm.width,
          height: ppm.height,
          dpi: dpi,
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
          totalPages: pages.length,
        ));
        sink.add(_encodePixels(ppm.pixels, ppm.width, ppm.height, 3));
        // Keep memory bounded on long jobs.
        await sink.flush();
      }
    } finally {
      await sink.close();
    }
  }

  /// Encodes raw pixel pages (8-bit RGB, or 8-bit grayscale) into one PWG
  /// Raster file.
  ///
  /// Each page is read row by row, so a 600 dpi page never has to be held in
  /// memory in full. Grayscale pages are written as `sgray_8` (CUPS colour
  /// space 18) and colour pages as `srgb_8` (colour space 19).
  static Future<void> encodeRawPages({
    required List<PwgRawPage> pages,
    required int dpi,
    required int pageWidthPt,
    required int pageHeightPt,
    required bool grayscale,
    required File output,
  }) async {
    final bpp = grayscale ? 1 : 3;
    final sink = output.openWrite();
    try {
      sink.add(syncWord);
      for (final page in pages) {
        final expected = page.width * page.height * bpp;
        final actual = await page.file.length();
        if (actual != expected) {
          throw Exception(
            'Raster page ${page.file.path} has $actual bytes, '
            'expected $expected',
          );
        }

        sink.add(_buildPageHeader(
          width: page.width,
          height: page.height,
          dpi: dpi,
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
          totalPages: pages.length,
          bpp: bpp,
          grayscale: grayscale,
        ));
        await _encodeRawFile(page.file, page.width, page.height, bpp, sink);
      }
    } finally {
      await sink.close();
    }
  }

  /// Public wrapper so the Android native encoder can write the exact same
  /// page header without duplicating the layout.
  static Uint8List buildPageHeader({
    required int width,
    required int height,
    required int dpi,
    required int pageWidthPt,
    required int pageHeightPt,
    required int totalPages,
    int bpp = 3,
    bool grayscale = false,
  }) =>
      _buildPageHeader(
        width: width,
        height: height,
        dpi: dpi,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
        totalPages: totalPages,
        bpp: bpp,
        grayscale: grayscale,
      );

  /// Builds the 1796-byte page header that follows the file's sync word.
  ///
  /// Field offsets follow CUPS' `cups_page_header2_t`; PWG Raster stores
  /// numbers in network (big-endian) byte order.
  static Uint8List _buildPageHeader({
    required int width,
    required int height,
    required int dpi,
    required int pageWidthPt,
    required int pageHeightPt,
    required int totalPages,
    int bpp = 3,
    bool grayscale = false,
  }) {
    final header = Uint8List(_headerSize);

    // MediaClass must be "PwgRaster".
    const mediaClass = 'PwgRaster';
    for (var i = 0; i < mediaClass.length; i++) {
      header[i] = mediaClass.codeUnitAt(i);
    }

    void be32(int offset, int value) {
      header[offset] = (value >> 24) & 0xff;
      header[offset + 1] = (value >> 16) & 0xff;
      header[offset + 2] = (value >> 8) & 0xff;
      header[offset + 3] = value & 0xff;
    }

    // Standard page-device values.
    be32(276, dpi); // HWResolution[0]
    be32(280, dpi); // HWResolution[1]
    be32(352, pageWidthPt); // PageSize[0]
    be32(356, pageHeightPt); // PageSize[1]

    // CUPS page-device values.
    be32(372, width); // cupsWidth
    be32(376, height); // cupsHeight
    be32(380, 0); // cupsMediaType
    be32(384, 8); // cupsBitsPerColor
    be32(388, bpp * 8); // cupsBitsPerPixel
    be32(392, width * bpp); // cupsBytesPerLine
    be32(396, 0); // cupsColorOrder (chunked)
    be32(400, grayscale ? 18 : 19); // cupsColorSpace (sgray_8 / sRGB)
    be32(404, 0); // cupsCompression (PWG rows are RLE encoded)
    be32(408, 0); // cupsRowCount
    be32(412, 0); // cupsRowFeed
    be32(416, 0); // cupsRowStep
    be32(420, grayscale ? 1 : 3); // cupsNumColors

    // TotalPageCount (0 would mean "unknown").
    be32(452, totalPages);

    // PWG integer slots 1/2: cross-feed and feed transforms.
    be32(452 + 4 * 1, 1);
    be32(452 + 4 * 2, 1);

    return header;
  }

  /// Streams a raw pixel file into the sink, padded rows not included.
  ///
  /// Rows are read in blocks (and output is flushed in blocks) so a large
  /// 300 dpi page needs a few dozen I/O turns instead of thousands, which is
  /// the difference between seconds and minutes on Android. Identical
  /// consecutive rows are coalesced with a row-repeat count, as the PWG RLE
  /// format allows.
  static Future<void> _encodeRawFile(
    File file,
    int width,
    int height,
    int bpp,
    IOSink sink,
  ) async {
    final rowBytes = width * bpp;
    final raf = await file.open();
    try {
      // Read a block of rows at a time to cut down on async I/O round trips.
      const targetBlockBytes = 256 * 1024;
      final rowsPerBlock =
          (targetBlockBytes ~/ rowBytes).clamp(1, 128);
      var block = Uint8List(0);
      var blockStartRow = 0;
      var blockRows = 0;
      var nextRowToRead = 0;

      Future<Uint8List?> readRow() async {
        if (nextRowToRead >= height) return null;
        if (nextRowToRead >= blockStartRow + blockRows) {
          blockStartRow = nextRowToRead;
          final remaining = height - blockStartRow;
          final wantRows = remaining < rowsPerBlock ? remaining : rowsPerBlock;
          final wantBytes = wantRows * rowBytes;
          // Allocate a fresh block: row views may still be held by the
          // look-ahead row from the previous block.
          block = Uint8List(wantBytes);
          var filled = 0;
          while (filled < wantBytes) {
            final got = await raf.readInto(block, filled, wantBytes - filled);
            if (got <= 0) {
              throw Exception(
                'Unexpected end of raster file ${file.path}',
              );
            }
            filled += got;
          }
          blockRows = wantRows;
        }
        final localRow = nextRowToRead - blockStartRow;
        nextRowToRead++;
        final start = localRow * rowBytes;
        return Uint8List.sublistView(block, start, start + rowBytes);
      }

      // Worst case per row: every pixel literal, plus control byte per 128.
      final scratch = Uint8List(rowBytes + rowBytes ~/ 128 + 8);
      final out = BytesBuilder(copy: true);
      const flushThreshold = 64 * 1024;

      Uint8List? current = await readRow();
      Uint8List? pending;
      var y = 0;
      while (y < height) {
        var repeat = 1;
        while (repeat < 256 && y + repeat < height) {
          final next = await readRow();
          if (next == null || !_sameRows(current!, next, rowBytes)) {
            pending = next;
            break;
          }
          repeat++;
        }

        out.addByte(repeat - 1);
        final length = _encodeRow(current!, 0, rowBytes, bpp, scratch);
        // BytesBuilder copies, so reusing `scratch` is safe.
        out.add(Uint8List.sublistView(scratch, 0, length));

        y += repeat;
        if (y < height) {
          current = pending ?? await readRow();
          pending = null;
        }
        if (out.length >= flushThreshold) {
          sink.add(out.takeBytes());
          await sink.flush();
        }
      }
      if (out.isNotEmpty) {
        sink.add(out.takeBytes());
      }
    } finally {
      await raf.close();
    }
  }

  /// RLE-encodes every row, coalescing identical consecutive rows.
  static Uint8List _encodePixels(
    Uint8List pixels,
    int width,
    int height,
    int bpp,
  ) {
    final rowBytes = width * bpp;
    final builder = BytesBuilder(copy: true);
    // Worst case per row: every pixel literal, plus control byte per 128.
    final scratch = Uint8List(rowBytes + rowBytes ~/ 128 + 8);

    var y = 0;
    while (y < height) {
      var repeat = 1;
      while (repeat < 256 &&
          y + repeat < height &&
          _rowsEqualAt(
            pixels,
            y * rowBytes,
            (y + repeat) * rowBytes,
            rowBytes,
          )) {
        repeat++;
      }

      builder.addByte(repeat - 1);
      final length = _encodeRow(
        pixels,
        y * rowBytes,
        rowBytes,
        bpp,
        scratch,
      );
      // BytesBuilder copies, so reusing `scratch` is safe.
      builder.add(Uint8List.sublistView(scratch, 0, length));
      y += repeat;
    }

    return builder.takeBytes();
  }

  /// Encodes one row using CUPS' modified PackBits scheme.
  ///
  /// * `0x00..0x7f`: repeat the next pixel `value + 1` times.
  /// * `0x81..0xff`: `257 - value` literal pixels follow.
  static int _encodeRow(
    Uint8List src,
    int start,
    int length,
    int bpp,
    Uint8List out,
  ) {
    var written = 0;
    var i = 0;

    while (i < length) {
      // How many identical pixels start here?
      var run = 1;
      while (run < 128 &&
          i + run * bpp < length &&
          _pixelEquals(src, start + i, start + i + run * bpp, bpp)) {
        run++;
      }

      if (run > 1) {
        out[written++] = run - 1;
        for (var k = 0; k < bpp; k++) {
          out[written++] = src[start + i + k];
        }
        i += run * bpp;
        continue;
      }

      // Literal run: include pixels until the next one starts a repeat.
      var count = 1;
      while (count < 128 &&
          i + (count + 1) * bpp < length &&
          !_pixelEquals(
            src,
            start + i + count * bpp,
            start + i + (count + 1) * bpp,
            bpp,
          )) {
        count++;
      }

      out[written++] = (257 - count) & 0xff;
      final end = start + i + count * bpp;
      for (var p = start + i; p < end; p++) {
        out[written++] = src[p];
      }
      i += count * bpp;
    }

    return written;
  }

  static bool _pixelEquals(Uint8List bytes, int a, int b, int bpp) {
    for (var k = 0; k < bpp; k++) {
      if (bytes[a + k] != bytes[b + k]) return false;
    }
    return true;
  }

  /// Compares two rows held in separate buffers.
  static bool _sameRows(Uint8List a, Uint8List b, int length) {
    for (var i = 0; i < length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Compares two rows at different offsets inside one buffer.
  static bool _rowsEqualAt(Uint8List bytes, int a, int b, int length) {
    for (var i = 0; i < length; i++) {
      if (bytes[a + i] != bytes[b + i]) return false;
    }
    return true;
  }
}

/// A page raster stored as raw pixels in a file.
///
/// Pixels are top-to-bottom with no padding: 3 bytes per pixel (RGB) for
/// colour jobs or 1 byte per pixel for grayscale jobs.
class PwgRawPage {
  const PwgRawPage({
    required this.file,
    required this.width,
    required this.height,
  });

  final File file;
  final int width;
  final int height;
}

/// A binary PPM (P6) image.
class PpmImage {
  const PpmImage({
    required this.width,
    required this.height,
    required this.pixels,
  });

  final int width;
  final int height;

  /// 8-bit RGB pixels, top-to-bottom.
  final Uint8List pixels;

  static Future<PpmImage> read(File file) async {
    final bytes = await file.readAsBytes();
    if (bytes.length < 15 || bytes[0] != 0x50 || bytes[1] != 0x36) {
      throw Exception('Not a binary PPM (P6) file: ${file.path}');
    }

    var pos = 2;
    int next() {
      // Skip whitespace and comments.
      while (pos < bytes.length) {
        final c = bytes[pos];
        if (c == 0x23) {
          while (pos < bytes.length && bytes[pos] != 0x0a) {
            pos++;
          }
        } else if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
          pos++;
        } else {
          break;
        }
      }
      final start = pos;
      while (pos < bytes.length &&
          bytes[pos] >= 0x30 &&
          bytes[pos] <= 0x39) {
        pos++;
      }
      if (start == pos) {
        throw Exception('Malformed PPM header: ${file.path}');
      }
      return int.parse(String.fromCharCodes(bytes.sublist(start, pos)));
    }

    final width = next();
    final height = next();
    final maxValue = next();
    if (maxValue != 255) {
      throw Exception('Unsupported PPM max value $maxValue');
    }

    // Exactly one whitespace byte separates the header from binary data.
    if (pos < bytes.length && bytes[pos] == 0x0d) pos++;
    pos++;

    final expected = width * height * 3;
    if (bytes.length - pos < expected) {
      throw Exception(
        'Truncated PPM: expected $expected bytes, '
        'found ${bytes.length - pos}',
      );
    }

    return PpmImage(
      width: width,
      height: height,
      pixels: Uint8List.sublistView(bytes, pos, pos + expected),
    );
  }
}
