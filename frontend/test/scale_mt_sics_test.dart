// The scale's language (ADR-106): the Mettler Toledo JE3002GE speaks MT-SICS
// over RS-232 -- each answer a line ending CR LF. A weight is read only as the
// scale says it, in grams; a weight that is not stable, an overload, another
// unit or an error is said, never written into a field. A piece is captured
// once it is stable, and the next only after the pan was empty again -- so a
// piece left on the scale is never registered twice.

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/scale/mt_sics.dart';

void main() {
  group('an answer read', () {
    test('a stable weight and a moving one, in grams', () {
      final stable = MtSics.parse('S S      12.34 g');
      expect(stable, isA<ScaleWeight>());
      expect((stable as ScaleWeight).grams, 12.34);
      expect(stable.stable, isTrue);
      final moving = MtSics.parse('S D      12.30 g') as ScaleWeight;
      expect((moving.grams, moving.stable), (12.30, false));
      expect((MtSics.parse('S S     -0.01 g') as ScaleWeight).grams, -0.01);
    });

    test('another unit is refused: the pan says grams or nothing', () {
      final r = MtSics.parse('S S       1.20 ct');
      expect(r, isA<ScaleRefusal>());
      expect((r as ScaleRefusal).kind, ScaleRefusalKind.unit);
    });

    test('busy, overload, underload and the scale\'s errors, each its kind', () {
      final kinds = {
        'S I': ScaleRefusalKind.busy,
        'S +': ScaleRefusalKind.overload,
        'S -': ScaleRefusalKind.underload,
        'ES': ScaleRefusalKind.error,
        'ET': ScaleRefusalKind.error,
        'EL': ScaleRefusalKind.error,
        'Z I': ScaleRefusalKind.busy,
        'T +': ScaleRefusalKind.overload,
      };
      for (final MapEntry(key: line, value: kind) in kinds.entries) {
        final r = MtSics.parse(line);
        expect(r, isA<ScaleRefusal>(), reason: line);
        expect((r as ScaleRefusal).kind, kind, reason: line);
        expect(r.words, isNotEmpty, reason: '$line: said in words');
      }
    });

    test('zeroed, tared, and the scale\'s model', () {
      expect(MtSics.parse('Z A'), isA<ScaleZeroed>());
      final tared = MtSics.parse('T S       1.20 g');
      expect((tared as ScaleTared).grams, 1.20);
      final info = MtSics.parse('I2 A "JE3002GE        3200.0 g"');
      expect((info as ScaleInfo).text, 'JE3002GE        3200.0 g');
    });

    test('a line not understood is kept as it came, never a weight', () {
      final r = MtSics.parse('hello');
      expect(r, isA<ScaleUnknown>());
      expect((r as ScaleUnknown).raw, 'hello');
      expect(MtSics.parse('S S   abc g'), isA<ScaleUnknown>());
    });

    test('the commands sent end CR LF', () {
      expect(MtSics.streamWeights, 'SIR\r\n');
      expect(MtSics.zero, 'Z\r\n');
      expect(MtSics.tare, 'T\r\n');
      expect(MtSics.model, 'I2\r\n');
      expect(MtSics.stop, '@\r\n');
    });
  });

  group('lines from the port', () {
    test('chunks joined into lines at CR LF, a part kept for the next chunk', () {
      final lines = ScaleLines();
      expect(lines.add('S S    12.'), isEmpty);
      expect(lines.add('34 g\r\nS D'), ['S S    12.34 g']);
      expect(lines.add('   12.30 g\r\n\r\nZ A\n'), ['S D   12.30 g', 'Z A']);
    });
  });

  group('a piece captured', () {
    // stable and held a second, as the scale says a piece lying still (ScaleService measures the hold)
    ScaleWeight w(double g, {bool stable = true, Duration? held}) =>
        ScaleWeight(g, stable: stable, heldFor: held ?? (stable ? ScaleCapture.hold : Duration.zero));

    test('not before the pan was seen empty: a piece already on it is not taken', () {
      final c = ScaleCapture();
      expect(c.feed(w(12.34)), isNull);
      expect(c.feed(w(0.00)), isNull);
      expect(c.armed, isTrue);
    });

    test('once stable; moving first, then held; never twice for one piece', () {
      final c = ScaleCapture();
      c.feed(w(0.00));
      expect(c.feed(w(12.30, stable: false)), isNull);
      expect(c.feed(w(12.34)), 12.34);
      expect(c.feed(w(12.34)), isNull, reason: 'still on the pan');
      expect(c.feed(w(12.36)), isNull, reason: 'a drift is not a new piece');
    });

    test('the pan empty again, the next piece is taken', () {
      final c = ScaleCapture();
      c.feed(w(0.00));
      expect(c.feed(w(14.37)), 14.37);
      expect(c.feed(w(0.00, stable: false)), isNull);
      expect(c.feed(w(15.43, stable: false)), isNull);
      expect(c.feed(w(15.43)), 15.43);
    });

    test('a pan left a hair below zero is empty too', () {
      final c = ScaleCapture();
      c.feed(w(-0.01));
      expect(c.armed, isTrue);
      expect(c.feed(w(1.54)), 1.54);
    });

    // the owner, 11 Dec 2026: «طباعة اوزان بوزن اقل من ملي جرام رغم ان الوزن يتعدا الجرامات»
    test('a trace between two pieces -- 0.01, 0.08 -- is the pan empty, never a piece', () {
      final c = ScaleCapture();
      c.feed(w(0.00));
      expect(c.feed(w(0.01)), isNull);
      expect(c.feed(w(0.08)), isNull);
      expect(c.armed, isTrue, reason: 'still waiting for the piece');
      expect(c.feed(w(2.17)), 2.17);
    });

    test('stable at once is not enough: the same figure a second before it is taken', () {
      final c = ScaleCapture();
      c.feed(w(0.00));
      expect(c.feed(w(0.48, held: Duration.zero)), isNull, reason: 'the scale said stable, still settling');
      expect(c.feed(w(0.56, held: const Duration(milliseconds: 400))), isNull);
      expect(c.feed(w(0.56, held: const Duration(seconds: 1))), 0.56);
    });

    test('released on demand: the station asks again after the field was cleared by hand', () {
      final c = ScaleCapture();
      c.feed(w(0.00));
      expect(c.feed(w(14.37)), 14.37);
      c.rearm();
      expect(c.feed(w(14.37)), 14.37);
    });
  });
}
