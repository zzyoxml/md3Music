import 'dart:async';

import 'package:flutter/foundation.dart';

/// A completed gapless boundary where leading and/or trailing silence was cut.
@immutable
class GaplessSkipNotice {
  const GaplessSkipNotice({required this.skipped, required this.serial});

  final Duration skipped;

  /// Distinguishes consecutive notices with the same duration so the overlay
  /// replays its entrance animation instead of ignoring an unchanged value.
  final int serial;
}

/// Formats one decimal of seconds, rounded the same way as the notice text.
/// Returns an empty string below 0.05 s, where one decimal would display 0.0.
String formatGaplessSkipNotice(Duration skipped) {
  if (skipped <= Duration.zero) return '';
  final tenths = (skipped.inMilliseconds / 100).round();
  if (tenths <= 0) return '';
  return '跳过 ${(tenths / 10).toStringAsFixed(1)} 秒';
}

/// Keeps the top-center notice visible for a short, fixed interval. Native
/// playback reports the exact amount only after the next audible block arrives.
class GaplessSkipNoticeController extends ValueNotifier<GaplessSkipNotice?> {
  GaplessSkipNoticeController._() : super(null);

  static final GaplessSkipNoticeController instance =
      GaplessSkipNoticeController._();

  static const Duration visibility = Duration(milliseconds: 3200);

  int _serial = 0;
  Timer? _hideTimer;

  void show(Duration skipped) {
    if (formatGaplessSkipNotice(skipped).isEmpty) return;
    _hideTimer?.cancel();
    final serial = ++_serial;
    value = GaplessSkipNotice(skipped: skipped, serial: serial);
    _hideTimer = Timer(visibility, () {
      if (value?.serial == serial) value = null;
    });
  }

  /// Clears any pending auto-hide timer. Used by tests and explicit dismissal.
  @visibleForTesting
  void hide() {
    _hideTimer?.cancel();
    _hideTimer = null;
    value = null;
  }
}
