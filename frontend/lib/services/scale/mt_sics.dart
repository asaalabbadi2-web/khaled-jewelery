/// The scale's language (ADR-106): the shop's Mettler Toledo JE3002GE speaks
/// MT-SICS over RS-232, each answer a line ending CR LF. This reads its lines
/// and says what they are; it decides nothing about a piece.
///
/// A weight is the scale's, in grams, at its own 0.01 g -- never another unit,
/// never one it did not call stable when it is taken (ScaleCapture).
library;

/// What a line from the scale says.
sealed class ScaleAnswer {
  const ScaleAnswer();
}

/// A weight: stable (`S S`) or still moving (`S D`) -- and, stable, how long the
/// scale has said this same figure (ScaleService): the scale calls a weight stable
/// at the slightest pause (the owner, 11 Dec 2026: «الميزان يستقر ويتحرك بابسط حركه»).
class ScaleWeight extends ScaleAnswer {
  const ScaleWeight(this.grams, {required this.stable, this.heldFor = Duration.zero});
  final double grams;
  final bool stable;
  final Duration heldFor;

  /// Stable, and the same figure for [ScaleCapture.hold]: a weight to take.
  bool get held => stable && heldFor >= ScaleCapture.hold;

  ScaleWeight holding(Duration d) => ScaleWeight(grams, stable: stable, heldFor: d);

  @override
  String toString() => 'ScaleWeight($grams, stable: $stable, held: ${heldFor.inMilliseconds} ms)';
}

enum ScaleRefusalKind { busy, overload, underload, unit, error }

/// The scale could not answer with a weight in grams -- said in the shop's words.
class ScaleRefusal extends ScaleAnswer {
  const ScaleRefusal(this.kind, this.words, this.raw);
  final ScaleRefusalKind kind;
  final String words;
  final String raw;
}

/// `Z A`: the scale was zeroed.
class ScaleZeroed extends ScaleAnswer {
  const ScaleZeroed();
}

/// `T S`: a tare was taken, its grams.
class ScaleTared extends ScaleAnswer {
  const ScaleTared(this.grams);
  final double grams;
}

/// `I2 A "..."`: the scale's model and capacity, as it says them.
class ScaleInfo extends ScaleAnswer {
  const ScaleInfo(this.text);
  final String text;
}

/// A line not understood: kept as it came, never a weight.
class ScaleUnknown extends ScaleAnswer {
  const ScaleUnknown(this.raw);
  final String raw;
}

abstract final class MtSics {
  /// Weights sent on and on, stable or not (`SIR`) -- the station's live reading.
  static const streamWeights = 'SIR\r\n';
  static const zero = 'Z\r\n';
  static const tare = 'T\r\n';
  static const model = 'I2\r\n';

  /// `@`: the scale reset, its repeated sending stopped.
  static const stop = '@\r\n';

  static const _busy = 'الميزان مشغول: انتظر لحظة ثم أعد';
  static const _over = 'حمل زائد على الميزان';
  static const _under = 'الميزان تحت الصفر: صفّره';
  static const _error = 'الميزان لم يفهم الأمر: تحقّق من إعداد الاتصال';

  static ScaleAnswer parse(String line) {
    final raw = line.trim();
    final parts = raw.split(RegExp(r'\s+'));
    if (parts.isEmpty || raw.isEmpty) return ScaleUnknown(raw);
    final id = parts[0];
    if (id == 'ES' || id == 'ET' || id == 'EL') {
      return ScaleRefusal(ScaleRefusalKind.error, _error, raw);
    }
    if (id == 'I2' && parts.length >= 2 && parts[1] == 'A') {
      final quoted = RegExp(r'"(.*)"').firstMatch(raw);
      return ScaleInfo(quoted?.group(1) ?? raw.substring(raw.indexOf('A') + 1).trim());
    }
    if (parts.length < 2) return ScaleUnknown(raw);
    final status = parts[1];
    switch (status) {
      case 'I':
        return ScaleRefusal(ScaleRefusalKind.busy, _busy, raw);
      case '+':
        return ScaleRefusal(ScaleRefusalKind.overload, _over, raw);
      case '-':
        return ScaleRefusal(ScaleRefusalKind.underload, _under, raw);
    }
    if (id == 'Z' && status == 'A') return const ScaleZeroed();
    final weighs = (id == 'S' && (status == 'S' || status == 'D')) || (id == 'T' && status == 'S');
    if (!weighs || parts.length < 4) return ScaleUnknown(raw);
    final grams = double.tryParse(parts[2]);
    if (grams == null) return ScaleUnknown(raw);
    final unit = parts[3];
    if (unit != 'g') {
      return ScaleRefusal(ScaleRefusalKind.unit, 'الميزان يزن بغير الجرام ($unit): اضبطه على g', raw);
    }
    if (id == 'T') return ScaleTared(grams);
    return ScaleWeight(grams, stable: status == 'S');
  }
}

/// The port's chunks joined into the scale's lines at CR LF (or LF); a part
/// kept until the rest arrives; empty lines dropped.
class ScaleLines {
  final _pending = StringBuffer();

  List<String> add(String chunk) {
    _pending.write(chunk);
    final text = _pending.toString();
    final cut = text.lastIndexOf('\n');
    if (cut < 0) return const [];
    _pending
      ..clear()
      ..write(text.substring(cut + 1));
    return [
      for (final line in text.substring(0, cut).split('\n'))
        if (line.replaceAll('\r', '').trim().isNotEmpty) line.replaceAll('\r', '').trim(),
    ];
  }
}

/// A piece taken from the scale (ADR-106): once its weight is stable, and the
/// next only after the pan was empty again. Not before the pan was seen empty
/// -- a piece left on it from before is not taken -- and a drift of a piece
/// still on the pan is not a new one.
class ScaleCapture {
  /// Below this the pan is empty, and no piece's weight is taken from it: the
  /// shop's scale read 0.01 and 0.08 g stable between two pieces and they were
  /// coded as pieces (KJ-001446, KJ-001454, KJ-001721 on 10 Dec 2026); the
  /// lightest piece coded is 0.43 g. A piece lighter than this is typed.
  static const empty = 0.10;

  /// How long a stable figure must stay the same before it is taken -- not the
  /// first instant the scale calls it stable: 0.48 was taken for a 0.56 g piece
  /// still settling (the owner, 11 Dec 2026: «ثانية مناسبة»).
  static const hold = Duration(seconds: 1);

  bool _armed = false;
  bool get armed => _armed;

  /// The grams to take, or null.
  double? feed(ScaleWeight w) {
    if (w.grams < empty) {
      _armed = true;
      return null;
    }
    if (!_armed || !w.held) return null;
    _armed = false;
    return w.grams;
  }

  /// Taken again without lifting the piece: asked by the screen, never by itself.
  void rearm() => _armed = true;
}
