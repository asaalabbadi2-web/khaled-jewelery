// The app knows no reader maker outside its driver (ADR-111 ب4; the owner, 5 Dec 2026: «النصوص والضبط اليس من
// الافضل ان تكون عامه وليست خاصه بقوارئ seuic فربما عميل قد يكون لديه قارئ من شركه اخرى؟»). A shop's reader
// may be another maker's: what the user reads, and the Dart that decides, name none -- the maker is a fact the
// reader reports (shown as it came), and its library is one driver on the Android side, beside the others.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Makers and their own apps, as they could be written into a screen or a rule.
final _makers = RegExp(r'seuic|uhftool|chainway|zebra|honeywell|urovo|\batid\b', caseSensitive: false);

void main() {
  test('no reader maker is named in the app (lib/), its comments aside', () {
    final found = <String>[];
    final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    for (final file in files) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        // the label printers' own brand (ZEBRA, its ZPL) is a printer, not a reader: said in its own screens
        if (file.path.contains('label_print') || file.path.contains('zpl')) continue;
        if (_makers.hasMatch(line)) found.add('${file.path}:${i + 1}: $line');
      }
    }
    expect(found, isEmpty, reason: 'a maker named in the app:\n${found.join('\n')}');
  });
}
