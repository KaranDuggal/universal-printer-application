import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/services/ipp_client.dart';
import 'package:myprinter/services/print_service.dart';

IppResponse _response({
  Map<String, List<String>> keywords = const {},
  Map<String, bool> booleans = const {},
}) {
  final attributes = <String, List<IppAttribute>>{};
  keywords.forEach((name, values) {
    attributes[name] = [
      for (final value in values)
        IppAttribute(0x44, Uint8List.fromList(utf8.encode(value))),
    ];
  });
  booleans.forEach((name, value) {
    attributes[name] = [
      IppAttribute(0x22, Uint8List.fromList([value ? 1 : 0])),
    ];
  });
  return IppResponse(
    statusCode: 0,
    httpStatus: 200,
    statusMessage: 'successful-ok',
    attributes: attributes,
  );
}

void main() {
  group('inferDuplexSupport', () {
    test('one-sided only means manual duplex', () {
      expect(
        inferDuplexSupport(
          _response(keywords: {
            'sides-supported': ['one-sided'],
          }),
          makeAndModel: 'Some Printer',
        ),
        isFalse,
      );
    });

    test('two-sided keyword means automatic duplex', () {
      expect(
        inferDuplexSupport(
          _response(keywords: {
            'sides-supported': ['one-sided', 'two-sided-long-edge'],
          }),
          makeAndModel: 'Some Printer',
        ),
        isTrue,
      );
    });

    test('falls back to the duplex-supported boolean', () {
      expect(
        inferDuplexSupport(
          _response(booleans: {'duplex-supported': false}),
          makeAndModel: 'Some Printer',
        ),
        isFalse,
      );
      expect(
        inferDuplexSupport(
          _response(booleans: {'duplex-supported': true}),
          makeAndModel: 'Some Printer',
        ),
        isTrue,
      );
    });

    test('sides-supported wins over duplex-supported', () {
      expect(
        inferDuplexSupport(
          _response(
            keywords: {
              'sides-supported': ['one-sided'],
            },
            booleans: {'duplex-supported': true},
          ),
          makeAndModel: 'Some Printer',
        ),
        isFalse,
      );
    });

    test('known Epson L325x models default to manual duplex', () {
      expect(
        inferDuplexSupport(
          _response(),
          makeAndModel: 'EPSON L3250 Series',
        ),
        isFalse,
      );
      expect(
        inferDuplexSupport(
          _response(),
          makeAndModel: 'EPSON L3252 Series',
        ),
        isFalse,
      );
    });

    test('returns null when the printer reports nothing usable', () {
      expect(
        inferDuplexSupport(_response(), makeAndModel: 'Some Printer'),
        isNull,
      );
    });
  });
}
