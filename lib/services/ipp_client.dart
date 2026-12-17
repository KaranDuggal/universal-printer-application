import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/print_options.dart';

/// Minimal, dependency-free IPP/2.0 client.
///
/// Speaks directly to a network printer (e.g. ipps://192.168.18.45:631/ipp/print)
/// so the app has full control over page order, colour mode and media size.
/// No CUPS server, no cloud relay.
class IppClient {
  IppClient({
    this.timeout = const Duration(seconds: 120),
  });

  final Duration timeout;

  static const int _opPrintJob = 0x0002;
  static const int _opValidateJob = 0x0004;
  static const int _opGetPrinterAttributes = 0x000B;

  static const int _tagNameWithoutLanguage = 0x42;
  static const int _tagKeyword = 0x44;
  static const int _tagUri = 0x45;
  static const int _tagCharset = 0x47;
  static const int _tagNaturalLanguage = 0x48;
  static const int _tagMimeMediaType = 0x49;

  static const int _groupOperation = 0x01;
  static const int _groupJob = 0x02;
  static const int _endOfAttributes = 0x03;

  int _requestId = 1;

  /// Sends a PWG raster document as a Print-Job (or Validate-Job) operation.
  Future<IppResponse> printJob({
    required PrintOptions options,
    required File document,
    required String jobName,
    bool validateOnly = false,
  }) async {
    final documentLength = await document.length();
    final operation = validateOnly ? _opValidateJob : _opPrintJob;

    return _attempt(
      options: options,
      buildHeader: (secure) => _buildPrintRequest(
        options: options,
        jobName: jobName,
        operation: operation,
        secure: secure,
      ),
      document: document,
      documentLength: documentLength,
      uploadTimeout: _uploadTimeoutFor(documentLength),
    );
  }

  /// Reads printer identity/state without printing anything.
  Future<IppResponse> getPrinterAttributes(PrintOptions options) {
    return _attempt(
      options: options,
      buildHeader: (secure) => _buildGetPrinterRequest(options, secure: secure),
    );
  }

  /// Generous but bounded: ~30 s per MB plus a minute of slack, because
  /// network printers on Wi-Fi can be much slower than the phone.
  Duration _uploadTimeoutFor(int bytes) {
    final mb = bytes / (1024 * 1024);
    final seconds = (60 + mb * 30).clamp(60, 300).round();
    return Duration(seconds: seconds);
  }

  Future<IppResponse> _attempt({
    required PrintOptions options,
    required Uint8List Function(bool secure) buildHeader,
    File? document,
    int documentLength = 0,
    Duration? uploadTimeout,
  }) async {
    final errors = <bool, Object>{};

    Future<IppResponse?> tryScheme(bool secure) async {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          final response = await _send(
            options: options,
            secure: secure,
            header: buildHeader(secure),
            document: document,
            documentLength: documentLength,
            uploadTimeout: uploadTimeout ?? timeout,
          );
          if (response.httpStatus == 426) {
            errors[secure] = 'printer requires a secure (TLS) connection';
            return null;
          }
          if (response.statusCode < 0) {
            errors[secure] = 'HTTP ${response.httpStatus}';
            return null;
          }
          return response;
        } catch (e) {
          errors[secure] = e;
          final retryable =
              document != null && e is IppTransportException && !e.bodySent;
          if (retryable && attempt == 0) {
            // The document never finished uploading, so the printer discarded
            // it. Drop the stalled connection and try once more.
            await Future<void>.delayed(const Duration(seconds: 2));
            continue;
          }
          return null;
        }
      }
      return null;
    }

    if (options.secure) {
      final response = await tryScheme(true);
      if (response != null) return response;

      // Only downgrade when TLS itself is unsupported. A stalled upload over
      // plain HTTP would just fail with a misleading "requires TLS".
      final secureError = errors[true];
      final cause = secureError is IppTransportException
          ? secureError.cause
          : secureError;
      if (cause is TlsException || cause is SocketException) {
        final plain = await tryScheme(false);
        if (plain != null) return plain;
      }
    } else {
      final plain = await tryScheme(false);
      if (plain != null) return plain;
    }

    final primary = options.secure ? errors[true] : errors[false];
    final fallback = options.secure ? errors[false] : errors[true];
    final message = StringBuffer(
      'Could not reach printer at ${options.printerHost}:${options.printerPort}',
    );
    if (primary != null) {
      message.write(' — ${_describe(primary)}');
    }
    if (fallback != null &&
        fallback != 'printer requires a secure (TLS) connection') {
      message.write(' (fallback: ${_describe(fallback)})');
    }
    throw Exception(message.toString());
  }

  String _describe(Object error) {
    final text = error.toString();
    return text.startsWith('Exception: ')
        ? text.substring('Exception: '.length)
        : text;
  }

  Future<IppResponse> _send({
    required PrintOptions options,
    required bool secure,
    required Uint8List header,
    File? document,
    int documentLength = 0,
    required Duration uploadTimeout,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    if (secure) {
      // Network printers use self-signed certificates.
      client.badCertificateCallback = (_, _, _) => true;
    }
    var bodySent = false;
    try {
      final scheme = secure ? 'https' : 'http';
      final uri = Uri.parse(
        '$scheme://${options.printerHost}:${options.printerPort}${options.printerPath}',
      );
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/ipp');
      // Never leave half-open keep-alive connections on the printer; a stale
      // one can block the next job for minutes.
      request.headers.set(HttpHeaders.connectionHeader, 'close');
      request.contentLength = header.length + documentLength;
      request.add(header);
      if (document != null) {
        await request.addStream(document.openRead()).timeout(uploadTimeout);
        bodySent = true;
      }
      final response = await request.close().timeout(timeout);
      final bytes = await _readAll(response).timeout(timeout);
      return _parseResponse(bytes, response.statusCode);
    } catch (e) {
      throw IppTransportException(e, bodySent: bodySent);
    } finally {
      client.close(force: true);
    }
  }

  Uint8List _buildPrintRequest({
    required PrintOptions options,
    required String jobName,
    required int operation,
    required bool secure,
  }) {
    final w = _IppWriter()
      ..u16(0x0101) // IPP/1.1
      ..u16(operation)
      ..u32(_requestId++)
      ..u8(_groupOperation);

    w.attrString(_tagCharset, 'attributes-charset', 'utf-8');
    w.attrString(_tagNaturalLanguage, 'attributes-natural-language', 'en');
    w.attrString(_tagUri, 'printer-uri', options.printerUriFor(secure));
    w.attrString(_tagNameWithoutLanguage, 'requesting-user-name', 'myprinter');
    w.attrString(_tagNameWithoutLanguage, 'job-name', jobName);
    w.attrString(_tagMimeMediaType, 'document-format', 'image/pwg-raster');

    w
      ..u8(_groupJob)
      ..attrInteger('copies', options.copies)
      ..attrString(_tagKeyword, 'sides', 'one-sided')
      ..attrString(
        _tagKeyword,
        'print-color-mode',
        options.colorMode == ColorMode.monochrome ? 'monochrome' : 'color',
      )
      ..attrEnum('print-quality', options.quality.ippValue)
      ..u8(_endOfAttributes);

    return w.takeBytes();
  }

  Uint8List _buildGetPrinterRequest(
    PrintOptions options, {
    required bool secure,
  }) {
    final w = _IppWriter()
      ..u16(0x0101)
      ..u16(_opGetPrinterAttributes)
      ..u32(_requestId++)
      ..u8(_groupOperation);
    w.attrString(_tagCharset, 'attributes-charset', 'utf-8');
    w.attrString(_tagNaturalLanguage, 'attributes-natural-language', 'en');
    w.attrString(_tagUri, 'printer-uri', options.printerUriFor(secure));
    w.attrString(_tagKeyword, 'requested-attributes', 'printer-make-and-model');
    w.attrString(_tagKeyword, 'requested-attributes', 'printer-state');
    w.attrString(_tagKeyword, 'requested-attributes', 'printer-state-reasons');
    w.attrString(_tagKeyword, 'requested-attributes', 'printer-location');
    // Used to tell automatic duplex printers from single-sided ones.
    w.attrString(_tagKeyword, 'requested-attributes', 'sides-supported');
    w.attrString(_tagKeyword, 'requested-attributes', 'sides-default');
    w.attrString(_tagKeyword, 'requested-attributes', 'duplex-supported');
    w.u8(_endOfAttributes);
    return w.takeBytes();
  }

  Future<Uint8List> _readAll(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  IppResponse _parseResponse(Uint8List bytes, int httpStatus) {
    if (bytes.length < 8) {
      return IppResponse(
        statusCode: -1,
        httpStatus: httpStatus,
        statusMessage: httpStatus == 426
            ? 'printer requires TLS'
            : 'Empty/invalid IPP response',
        attributes: const {},
      );
    }
    final data = ByteData.sublistView(bytes);
    final statusCode = data.getUint16(2);
    final attributes = <String, List<IppAttribute>>{};

    var offset = 8;
    while (offset < bytes.length) {
      final tag = bytes[offset++];
      if (tag == _endOfAttributes) break;
      if (tag < 0x10) continue; // group delimiter

      if (offset + 2 > bytes.length) break;
      final nameLength = data.getUint16(offset);
      offset += 2;
      if (offset + nameLength > bytes.length) break;
      final name = utf8.decode(
        bytes.sublist(offset, offset + nameLength),
        allowMalformed: true,
      );
      offset += nameLength;

      if (offset + 2 > bytes.length) break;
      final valueLength = data.getUint16(offset);
      offset += 2;
      if (offset + valueLength > bytes.length) break;
      final value = bytes.sublist(offset, offset + valueLength);
      offset += valueLength;

      attributes.putIfAbsent(name, () => []).add(IppAttribute(tag, value));
    }

    return IppResponse(
      statusCode: statusCode,
      httpStatus: httpStatus,
      statusMessage: ippStatusText(statusCode),
      attributes: attributes,
    );
  }
}

/// A transport-level failure while talking IPP over HTTP/TLS.
///
/// [bodySent] records whether the whole document finished uploading. The
/// printer discards an incomplete upload, so only jobs with a short body can
/// be retried; a complete upload that never got a reply must not be resent
/// blindly or the pages would print twice.
class IppTransportException implements Exception {
  IppTransportException(this.cause, {required this.bodySent});

  final Object cause;
  final bool bodySent;

  @override
  String toString() {
    final text = cause.toString();
    final detail = text.startsWith('Exception: ')
        ? text.substring('Exception: '.length)
        : text;
    if (bodySent) {
      return 'the whole document uploaded but the printer did not confirm the '
          'job ($detail) — check the printer before pressing Print again';
    }
    return detail;
  }
}

class IppAttribute {
  const IppAttribute(this.tag, this.value);

  final int tag;
  final Uint8List value;

  String get asText => utf8.decode(value, allowMalformed: true);

  int get asInt {
    if (value.length >= 4) {
      return ByteData.sublistView(value).getInt32(0);
    }
    if (value.length == 1) return value[0];
    return 0;
  }

  bool get asBool => value.isNotEmpty && value[0] != 0;
}

class IppResponse {
  const IppResponse({
    required this.statusCode,
    required this.httpStatus,
    required this.statusMessage,
    required this.attributes,
  });

  final int statusCode;
  final int httpStatus;
  final String statusMessage;
  final Map<String, List<IppAttribute>> attributes;

  bool get isSuccess => statusCode == 0x0000 || statusCode == 0x0001;

  IppAttribute? first(String name) {
    final list = attributes[name];
    return (list == null || list.isEmpty) ? null : list.first;
  }

  String? text(String name) => first(name)?.asText;

  /// Every value of a 1setOf attribute, e.g. `sides-supported`.
  List<String> texts(String name) =>
      (attributes[name] ?? const <IppAttribute>[])
          .map((attribute) => attribute.asText)
          .toList();

  int? integer(String name) => first(name)?.asInt;

  bool? boolean(String name) => first(name)?.asBool;

  @override
  String toString() {
    final buffer = StringBuffer()
      ..writeln('IPP status: $statusMessage (0x${statusCode.toRadixString(16)})');
    if (httpStatus != 200) buffer.writeln('HTTP status: $httpStatus');
    final jobId = integer('job-id');
    if (jobId != null) buffer.writeln('Job ID: $jobId');
    final jobUri = text('job-uri');
    if (jobUri != null) buffer.writeln('Job URI: $jobUri');
    final make = text('printer-make-and-model');
    if (make != null) buffer.writeln('Printer: $make');
    final state = integer('printer-state');
    if (state != null) buffer.writeln('Printer state: ${printerStateText(state)}');
    final reasons = text('printer-state-reasons');
    if (reasons != null && reasons != 'none') {
      buffer.writeln('State reasons: $reasons');
    }
    return buffer.toString().trimRight();
  }
}

class _IppWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  void u8(int value) => _builder.addByte(value & 0xff);

  void u16(int value) {
    _builder.addByte((value >> 8) & 0xff);
    _builder.addByte(value & 0xff);
  }

  void u32(int value) {
    _builder.addByte((value >> 24) & 0xff);
    _builder.addByte((value >> 16) & 0xff);
    _builder.addByte((value >> 8) & 0xff);
    _builder.addByte(value & 0xff);
  }

  void attr(int tag, String name, List<int> value) {
    final nameBytes = utf8.encode(name);
    u8(tag);
    u16(nameBytes.length);
    _builder.add(nameBytes);
    u16(value.length);
    _builder.add(value);
  }

  void attrString(int tag, String name, String value) {
    attr(tag, name, utf8.encode(value));
  }

  void attrInteger(String name, int value) {
    final data = ByteData(4)..setInt32(0, value);
    attr(0x21, name, data.buffer.asUint8List());
  }

  void attrEnum(String name, int value) {
    final data = ByteData(4)..setInt32(0, value);
    attr(0x23, name, data.buffer.asUint8List());
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

String ippStatusText(int code) {
  return switch (code) {
    0x0000 => 'successful-ok',
    0x0001 => 'successful-ok-ignored-or-substituted-attributes',
    0x0002 => 'successful-ok-conflicting-attributes',
    0x0400 => 'client-error-bad-request',
    0x0401 => 'client-error-forbidden',
    0x0402 => 'client-error-not-authenticated',
    0x0403 => 'client-error-not-possible',
    0x0404 => 'client-error-timeout',
    0x0405 => 'client-error-not-found',
    0x0406 => 'client-error-gone',
    0x0407 => 'client-error-request-entity-too-large',
    0x0408 => 'client-error-request-value-too-long',
    0x0409 => 'client-error-document-format-not-supported',
    0x040A => 'client-error-attributes-or-values-not-supported',
    0x040B => 'client-error-uri-scheme-not-supported',
    0x040C => 'client-error-charset-not-supported',
    0x040D => 'client-error-conflicting-attributes',
    0x0500 => 'server-error-internal-error',
    0x0501 => 'server-error-operation-not-supported',
    0x0502 => 'server-error-service-unavailable',
    0x0503 => 'server-error-version-not-supported',
    0x0504 => 'server-error-device-error',
    0x0505 => 'server-error-temporary-error',
    0x0506 => 'server-error-not-accepting-jobs',
    0x0507 => 'server-error-busy',
    0x0508 => 'server-error-job-canceled',
    0x0509 => 'server-error-multiple-document-jobs-not-supported',
    _ => 'unknown-status-0x${code.toRadixString(16)}',
  };
}

String printerStateText(int state) {
  return switch (state) {
    3 => 'idle',
    4 => 'processing',
    5 => 'stopped',
    _ => 'unknown',
  };
}
