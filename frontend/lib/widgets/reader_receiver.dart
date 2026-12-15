import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_semantic_colors.dart';
import '../services/reader_broadcast.dart';
import 'reader_capture.dart';
import 'reader_door.dart';

/// «استقبال القارئ» (the owner, 21 Nov 2026: «ما فائدة الحقل إذا كان لا يحمل
/// قيمة؟»): the handheld reader types each tag into the focused text field
/// (its Send mode Focus), and nowhere else -- so a field is the door it comes
/// in by, not a place a value is kept or typed. It is shown as what it is: a
/// panel that says whether the reader is heard -- «القارئ جاهز — اضغط زرّه»
/// while the field is focused, «اضغط هنا ليستقبل القارئ» when it is not --
/// and the last value taken. The field under it is not seen, opens no
/// on-screen keyboard (the reader needs none), and is emptied after each
/// value ([ReaderCapture.clearAfterRead]).
///
/// On the owner's reader the field lost its focus after each value (21 Nov
/// 2026: «يقرأ رمز ثم يفقد التركيز»): the panel takes it back by itself a
/// moment after, while its screen is the one shown -- never from a dialog
/// opened over it -- and Enter ends nothing.
///
/// Beside other fields -- the sale invoice's (the owner, 22 Nov 2026: «بمجرد
/// لمس الشاشة وضياع التركيز ... صوت قراءة ولا يوجد قراءة») -- it takes it back
/// whenever nothing holds the focus, a touch on the screen's blank among
/// them, and never from a field the user is typing in.
///
/// And it never moves the screen (the owner, 22 Nov 2026: «لا يمكنك التمرير
/// للأسفل»): a field taking the focus asks to be scrolled into view, and the
/// panel taking it back pulled the screen up to itself after every touch --
/// that request stops at the panel. Scrolled out of sight in a long list it
/// stays alive, so the reader is still heard down the page.
///
/// Its colour says what lasts (the owner, 22 Nov 2026: «تنتقل من الأخضر إلى
/// البرتقالي باستمرار»): the focus lost for a moment and taken back is not
/// shown -- «not heard» only when it stays so [unheardAfter].
///
/// On the reader app reading through its maker's library (ADR-111 ب6; the owner, 15 Dec 2026: «القراءة عن
/// طريق FOCUS هل لا زال هناك تأثير لها شكلًا ومضمونًا؟»): the reads do not come by the field, so the field's
/// focus says nothing -- the panel says the reader itself: not opened (and why), ready, reading. The field stays,
/// a door for a reader that types (a barcode reader on a computer).
///
/// [compact]: one icon, for a screen where the reader is not the matter --
/// the sale invoice's bar (the owner: «رمز القارئ في الزاوية العلوية اليسرى
/// يكفي»); the whole panel where it is -- «جرد بالمسح», «تحقّق من بطاقة».
class ReaderReceiver extends StatefulWidget {
  const ReaderReceiver({
    super.key,
    required this.capture,
    required this.focusNode,
    required this.fieldKey,
    this.compact = false,
    this.broadcast,
  });
  final ReaderCapture capture;

  /// The reader app's reader -- the app's own unless given (a test's).
  final ReaderBroadcast? broadcast;
  final FocusNode focusNode;
  final bool compact;

  /// The hidden field's key -- what a test types into, as the reader does.
  final Key fieldKey;

  @override
  State<ReaderReceiver> createState() => _ReaderReceiverState();
}

class _ReaderReceiverState extends State<ReaderReceiver>
    with AutomaticKeepAliveClientMixin, ReaderDoorFocus<ReaderReceiver> {
  @override
  bool get wantKeepAlive => true;

  @override
  FocusNode get doorNode => widget.focusNode;

  @override
  bool get doorHoldsFocus => true;

  /// What the panel shows: heard, unless unheard for [unheardAfter].
  bool _heard = true;
  Timer? _unheard;

  @override
  void dispose() {
    _unheard?.cancel();
    super.dispose();
  }

  /// How long unheard before it is shown so.
  static const unheardAfter = Duration(seconds: 1);

  @override
  void doorFocusChanged() {
    if (widget.focusNode.hasFocus) {
      _unheard?.cancel();
      if (!_heard) setState(() => _heard = true);
      return;
    }
    _unheard?.cancel();
    _unheard = Timer(unheardAfter, () {
      if (mounted && !widget.focusNode.hasFocus) setState(() => _heard = false);
    });
  }

  /// The door the reader comes in by: a real field, not seen, its taps the panel's.
  Widget _door() => StayPut(
    child: Opacity(
      opacity: 0,
      child: TextField(
        key: widget.fieldKey,
        controller: widget.capture.field,
        focusNode: widget.focusNode,
        autofocus: true,
        keyboardType: TextInputType.none,
        showCursor: false,
        enableInteractiveSelection: false,
        maxLines: null,
        expands: true,
        decoration: const InputDecoration.collapsed(hintText: null),
        onEditingComplete: () {}, // Enter ends nothing
        onChanged: (text) {
          widget.capture.typed(text);
          setState(() {});
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final reader = widget.broadcast ?? ReaderBroadcast.instance;
    if (!reader.library) return _panel(context, _heard ? _ready : _unheardState);
    return ListenableBuilder(listenable: reader, builder: (context, _) => _panel(context, _libraryState(reader)));
  }

  static const _ready = (heard: true, words: 'القارئ جاهز — اضغط زرّه', icon: Icons.sensors);
  static const _unheardState = (heard: false, words: 'اضغط هنا ليستقبل القارئ', icon: Icons.touch_app_outlined);

  /// The reader as its library says it -- the field's focus not looked at.
  static ({bool heard, String words, IconData icon}) _libraryState(ReaderBroadcast reader) {
    if (reader.error != null) return (heard: false, words: reader.error!, icon: Icons.sensors_off);
    if (!reader.sdkOpen) return (heard: false, words: 'لم يُفتح القارئ بعد', icon: Icons.sensors_off);
    if (reader.readingNow) return (heard: true, words: 'القارئ يقرأ…', icon: Icons.wifi_tethering);
    return _ready;
  }

  Widget _panel(BuildContext context, ({bool heard, String words, IconData icon}) state) {
    final theme = Theme.of(context);
    final tones = AppSemanticColors.of(context);
    final heard = state.heard;
    final tone = heard ? tones.ready : tones.warning;
    final last = widget.capture.lastWords;
    final door = _door();
    if (widget.compact) {
      return Semantics(
        key: const Key('reader-receiver'),
        label: state.words.split(' — ').first,
        child: Tooltip(
          message: state.words.split(' — ').first,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // the reader's mark on no fill -- not one of the card's filled buttons (the owner,
                // 22 Nov 2026) -- and a small dot its state
                Icon(
                  heard ? Icons.sensors : Icons.sensors_off,
                  key: const Key('reader-receiver-state'),
                  size: 24,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                PositionedDirectional(
                  end: 8,
                  bottom: 8,
                  child: Container(
                    key: const Key('reader-receiver-dot'),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: tone.fg,
                      shape: BoxShape.circle,
                      border: Border.all(color: theme.colorScheme.surface, width: 1.5),
                    ),
                  ),
                ),
                Positioned.fill(child: door),
              ],
            ),
          ),
        ),
      );
    }
    return Semantics(
      key: const Key('reader-receiver'),
      label: state.words,
      child: Stack(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: tone.container,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tone.fg),
            ),
            child: Row(
              children: [
                Icon(state.icon, color: tone.onContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        state.words,
                        key: const Key('reader-receiver-state'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: tone.onContainer,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (last != null)
                        Text(
                          last,
                          key: const Key('reader-receiver-last'),
                          style: theme.textTheme.bodySmall?.copyWith(color: tone.onContainer),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // the door the reader comes in by: a real field, not seen, its taps the panel's
          Positioned.fill(child: door),
        ],
      ),
    );
  }
}
