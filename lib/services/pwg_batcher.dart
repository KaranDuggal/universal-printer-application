import 'dart:io';
import 'dart:typed_data';

/// One IPP job worth of PWG Raster pages.
class PwgBatch {
  const PwgBatch({
    required this.file,
    required this.startPageIndex,
    required this.pageCount,
    required this.sizeBytes,
  });

  /// PWG Raster file with its own `RaS2` sync word.
  final File file;

  /// Zero-based index of this batch's first page in the printed order.
  final int startPageIndex;

  final int pageCount;
  final int sizeBytes;
}

/// Splits a large PWG Raster stream into printer-friendly smaller jobs.
///
/// Some printers (notably Epson EcoTank models) abort long single-job uploads
/// near the end with "connection reset by peer". Sending several small jobs
/// avoids that and also gives the UI useful per-batch progress.
///
/// A PWG Raster file starts with one `RaS2` sync word followed by pages, each
/// being a 1796-byte header plus RLE-compressed rows. Every batch produced
/// here gets its own sync word (and corrected `TotalPageCount` header field).
class PwgBatcher {
  static const int headerSize = 1796;
  static const int _totalPageCountOffset = 452;
  static const List<int> _syncWord = <int>[0x52, 0x61, 0x53, 0x32];

  /// Keep each printer job small enough that its upload finishes quickly,
  /// even on a slow Wi-Fi link or a printer with a tiny spool.
  static const int maxPagesPerJob = 8;
  static const int maxBytesPerJob = 4 * 1024 * 1024;

  static Future<List<PwgBatch>> split({
    required File source,
    required Directory workDir,
    int maxPages = maxPagesPerJob,
    int maxBytes = maxBytesPerJob,
  }) async {
    final spans = await _scanPages(source);
    if (spans.length <= 1) {
      return [
        PwgBatch(
          file: source,
          startPageIndex: 0,
          pageCount: spans.length,
          sizeBytes: await source.length(),
        ),
      ];
    }

    // Group consecutive pages without exceeding either limit. A single page
    // larger than `maxBytes` still gets its own batch.
    final groups = <List<_PageSpan>>[];
    var current = <_PageSpan>[];
    var currentBytes = 0;
    for (final span in spans) {
      final spanBytes = span.end - span.start;
      final tooManyPages = current.length >= maxPages;
      final tooLarge =
          current.isNotEmpty && currentBytes + spanBytes > maxBytes;
      if (current.isNotEmpty && (tooManyPages || tooLarge)) {
        groups.add(current);
        current = [];
        currentBytes = 0;
      }
      current.add(span);
      currentBytes += spanBytes;
    }
    if (current.isNotEmpty) groups.add(current);

    if (groups.length <= 1) {
      return [
        PwgBatch(
          file: source,
          startPageIndex: 0,
          pageCount: spans.length,
          sizeBytes: await source.length(),
        ),
      ];
    }

    final input = await source.open();
    try {
      final batches = <PwgBatch>[];
      var pageIndex = 0;
      final copyBuffer = Uint8List(64 * 1024);
      for (var g = 0; g < groups.length; g++) {
        final group = groups[g];
        final out = File('${workDir.path}/job-part-${g + 1}.pwg');
        final sink = await out.open(mode: FileMode.write);
        try {
          await sink.writeFrom(_syncWord);
          for (final span in group) {
            // Copy the header separately so we can patch TotalPageCount.
            input.setPositionSync(span.start);
            final header = Uint8List(headerSize);
            _readFully(input, header, 0, headerSize);
            _putBe32(header, _totalPageCountOffset, group.length);
            await sink.writeFrom(header);

            var pos = span.start + headerSize;
            while (pos < span.end) {
              input.setPositionSync(pos);
              final want = (span.end - pos).clamp(0, copyBuffer.length);
              final got = input.readIntoSync(copyBuffer, 0, want);
              if (got <= 0) {
                throw const FormatException('Unexpected end of PWG file');
              }
              await sink.writeFrom(copyBuffer, 0, got);
              pos += got;
            }
          }
        } finally {
          await sink.close();
        }
        batches.add(
          PwgBatch(
            file: out,
            startPageIndex: pageIndex,
            pageCount: group.length,
            sizeBytes: await out.length(),
          ),
        );
        pageIndex += group.length;
      }
      return batches;
    } finally {
      await input.close();
    }
  }

  /// Walks the header and RLE row stream of every page to find page offsets.
  static Future<List<_PageSpan>> _scanPages(File source) async {
    final raf = await source.open();
    try {
      final length = await raf.length();
      final reader = _SyncReader(raf, length);

      final sync = Uint8List(4);
      for (var i = 0; i < 4; i++) {
        sync[i] = reader.readByte();
      }
      if (sync[0] != 0x52 || sync[1] != 0x61 || sync[2] != 0x53) {
        throw const FormatException('Not a PWG Raster file');
      }

      final pages = <_PageSpan>[];
      final header = Uint8List(headerSize);
      while (reader.position < length) {
        final pageStart = reader.position;
        for (var i = 0; i < headerSize; i++) {
          header[i] = reader.readByte();
        }
        if (String.fromCharCodes(header, 0, 9) != 'PwgRaster') {
          throw const FormatException('Malformed PWG page header');
        }
        final data = ByteData.sublistView(header);
        final height = data.getUint32(376);
        final bitsPerPixel = data.getUint32(388);
        final bytesPerLine = data.getUint32(392);
        if (height == 0 || bytesPerLine == 0) {
          throw const FormatException('Empty PWG page');
        }
        // PWG RLE repeats "pixels", which are whole bytes even for 1-bit
        // data (bits per pixel 1 still uses one byte per RLE unit).
        final bpp = bitsPerPixel <= 8 ? 1 : (bitsPerPixel + 7) ~/ 8;

        var rows = 0;
        while (rows < height) {
          final repeat = reader.readByte() + 1;
          var filled = 0;
          while (filled < bytesPerLine) {
            final control = reader.readByte();
            if (control < 0x80) {
              reader.skip(bpp);
              filled += (control + 1) * bpp;
            } else if (control > 0x80) {
              final pixels = 257 - control;
              reader.skip(pixels * bpp);
              filled += pixels * bpp;
            }
            // 0x80 is a PackBits no-op.
          }
          rows += repeat;
        }
        pages.add(_PageSpan(pageStart, reader.position));
      }
      if (pages.isEmpty) {
        throw const FormatException('PWG file has no pages');
      }
      return pages;
    } finally {
      await raf.close();
    }
  }

  static void _readFully(
    RandomAccessFile raf,
    Uint8List buffer,
    int offset,
    int count,
  ) {
    var done = 0;
    while (done < count) {
      final got = raf.readIntoSync(buffer, offset + done, count - done);
      if (got <= 0) {
        throw const FormatException('Unexpected end of PWG file');
      }
      done += got;
    }
  }

  static void _putBe32(Uint8List bytes, int offset, int value) {
    bytes[offset] = (value >> 24) & 0xff;
    bytes[offset + 1] = (value >> 16) & 0xff;
    bytes[offset + 2] = (value >> 8) & 0xff;
    bytes[offset + 3] = value & 0xff;
  }
}

class _PageSpan {
  const _PageSpan(this.start, this.end);

  final int start;
  final int end;
}

/// Small synchronous buffered reader used while scanning PWG pages.
class _SyncReader {
  _SyncReader(this._raf, this._length);

  static const int _bufferSize = 64 * 1024;

  final RandomAccessFile _raf;
  final int _length;
  final Uint8List _buffer = Uint8List(_bufferSize);
  int _position = 0;
  int _bufferStart = 0;
  int _bufferLength = 0;

  int get position => _position;

  int readByte() {
    if (_position >= _length) {
      throw const FormatException('Unexpected end of PWG file');
    }
    if (_position < _bufferStart ||
        _position >= _bufferStart + _bufferLength) {
      _bufferStart = _position;
      _raf.setPositionSync(_position);
      _bufferLength = _raf.readIntoSync(_buffer);
      if (_bufferLength <= 0) {
        throw const FormatException('Unexpected end of PWG file');
      }
    }
    return _buffer[_position++ - _bufferStart];
  }

  void skip(int count) {
    if (count < 0 || _position + count > _length) {
      throw const FormatException('Truncated PWG bitmap');
    }
    _position += count;
  }
}
