import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:kupod_musicdisk/core/services/player_frame_driver.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/emphasize_effect.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/lyric_sweep_fill.dart';

/// 展示文本里的一个字符（字素）：UTF-16 区间 + 所属逐字单元。
@immutable
class KaraokeChar {
  const KaraokeChar(this.start, this.end, this.wordIndex, this.indexInWord);

  final int start;
  final int end;
  final int wordIndex;
  final int indexInWord;
}

/// 把逐字单元映射到展示文本（换行计划会插入 `\n`、丢弃行尾空格）。
///
/// 两侧都跳过空白后逐字素比对，任何一处对不上都返回 null，调用方退回整行高亮。
/// 含彩色 emoji 时同样返回 null：上色是按字形 alpha 填色，会把 emoji 变成色块。
List<KaraokeChar>? mapKaraokeChars(String display, List<LyricWord> words) {
  final List<KaraokeChar> out = <KaraokeChar>[];
  int cursor = 0;
  void skipSpace() {
    while (cursor < display.length && display[cursor].trim().isEmpty) {
      cursor++;
    }
  }

  for (int w = 0; w < words.length; w++) {
    int inWord = 0;
    for (final String char in words[w].text.characters) {
      if (char.trim().isEmpty) continue;
      if (char.runes.any((r) => r >= 0x1F000 && r < 0x20000 || r == 0xFE0F)) {
        return null;
      }
      skipSpace();
      if (!display.startsWith(char, cursor)) return null;
      out.add(KaraokeChar(cursor, cursor + char.length, w, inWord++));
      cursor += char.length;
    }
  }
  skipSpace();
  return out.isEmpty || cursor != display.length ? null : out;
}

/// 当前行配色。[accent] 非空时为「渐变赋色 / 背景增透」：光前沿处是 [accent]，
/// 唱过之后过渡到 [sung]；为空时直接由 [sung] 过渡到 [unsung]。
@immutable
class KaraokeColors {
  const KaraokeColors({
    required this.sung,
    required this.unsung,
    this.accent,
    this.glow,
  });

  final Color sung;
  final Color unsung;
  final Color? accent;

  /// 辉光颜色；null = 不发光。
  final Color? glow;

  @override
  bool operator ==(Object other) =>
      other is KaraokeColors &&
      other.sung == sung &&
      other.unsung == unsung &&
      other.accent == accent &&
      other.glow == glow;

  @override
  int get hashCode => Object.hash(sung, unsung, accent, glow);
}

/// 两次权威位置（约 200ms 一次）之间的平滑播放时钟。
///
/// 大跳变直接吸附；其余误差摊到后续每一帧里按比例收敛，时钟只会略快或略慢，
/// 不会停顿或倒退——停一帧、追一帧在缓慢的辉光上看起来就是抖动。
class KaraokeClock {
  KaraokeClock(int positionMs) : _ms = positionMs.toDouble(), _last = positionMs;

  static const int _seekJumpMs = 500;

  /// 权威位置停更（缓冲等）时最多外推这么久。
  static const double _maxExtrapolationMs = 400;

  /// 误差收敛速率（1/秒）。
  static const double _correctionRate = 3;

  double _ms;
  int _last;
  double _sinceLastMs = 0;

  double get ms => _ms;

  void advance(double dtSeconds, int authorityMs, {required bool playing}) {
    if (!playing) {
      if (authorityMs >= _ms || _ms - authorityMs > _seekJumpMs) {
        _ms = authorityMs.toDouble();
      }
      _last = authorityMs;
      _sinceLastMs = 0;
      return;
    }
    final double step = dtSeconds * 1000;
    if (authorityMs != _last) {
      final bool jumped = (authorityMs - _last).abs() > _seekJumpMs;
      _last = authorityMs;
      _sinceLastMs = 0;
      if (jumped) {
        _ms = authorityMs.toDouble();
        return;
      }
    } else {
      _sinceLastMs = math.min(_sinceLastMs + step, _maxExtrapolationMs);
      if (_sinceLastMs >= _maxExtrapolationMs) return;
    }
    final double error = authorityMs + _sinceLastMs - (_ms + step);
    final double correction =
        error * (1 - math.exp(-_correctionRate * dtSeconds));
    // 速度限制在 0.5~1.5 倍之间，保证始终向前
    _ms += step + correction.clamp(-step * 0.5, step * 0.5);
  }
}

/// M3E 当前行的逐字高亮。
///
/// [child] 必须最终落到一个 [RenderParagraph]：文字仍由它排版与绘制，本组件只
/// 按字形填色，因此换行、行高、对齐、语义与普通行完全一致。
class Md3KaraokeLine extends StatefulWidget {
  const Md3KaraokeLine({
    super.key,
    required this.words,
    required this.chars,
    required this.colors,
    required this.positionMs,
    required this.playing,
    required this.fontSize,
    required this.glowThresholdMs,
    required this.child,
  });

  final List<LyricWord> words;
  final List<KaraokeChar> chars;
  final KaraokeColors colors;
  final ValueListenable<int> positionMs;

  /// 正在播放且数据就绪；false 时停在当前进度、不产帧。
  final bool playing;
  final double fontSize;

  /// 触发辉光的最短字时长。
  final int glowThresholdMs;
  final Widget child;

  @override
  State<Md3KaraokeLine> createState() => Md3KaraokeLineState();
}

class Md3KaraokeLineState extends State<Md3KaraokeLine>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _tick());
  late final KaraokeClock _clock = KaraokeClock(widget.positionMs.value);
  late final ValueNotifier<double> _timeMs = ValueNotifier<double>(_clock.ms);
  final Stopwatch _watch = Stopwatch()..start();
  bool _ecoBound = false;
  bool _visible = true;

  /// 是否挂在共享 60fps 节拍上（省电模式）。
  @visibleForTesting
  bool get ecoDrivenForTest => _ecoBound;

  /// 是否有任一驱动源在产帧。
  @visibleForTesting
  bool get drivenForTest => _ecoBound || _ticker.isActive;

  /// 全行动画（含辉光尾巴与行末白化）结束的时刻。
  late double _endMs = _computeEnd();

  double _computeEnd() {
    double end = 0;
    for (final LyricWord word in widget.words) {
      end = math.max(end, (word.startTime + word.duration).toDouble());
      if (widget.colors.glow != null &&
          EmphasizeEffect.shouldEmphasize(
            word,
            thresholdMs: widget.glowThresholdMs,
          )) {
        // 逐字符错位最多 du/2.5，末字符凸起在 1.4×du 结束
        end = math.max(end, word.startTime + EmphasizeEffect.duMs(word) * 1.4);
      }
    }
    return end + kKaraokeTailMs;
  }

  @override
  void initState() {
    super.initState();
    widget.positionMs.addListener(_onPosition);
    LyricPreferences.instance.addListener(_syncDriver);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    _syncDriver();
  }

  @override
  void didUpdateWidget(Md3KaraokeLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionMs != widget.positionMs) {
      oldWidget.positionMs.removeListener(_onPosition);
      widget.positionMs.addListener(_onPosition);
    }
    _endMs = _computeEnd();
    _onPosition();
  }

  @override
  void dispose() {
    widget.positionMs.removeListener(_onPosition);
    LyricPreferences.instance.removeListener(_syncDriver);
    if (_ecoBound) PlayerFrameDriver.instance.removeListener(_tick);
    _ticker.dispose();
    _timeMs.dispose();
    super.dispose();
  }

  void _onPosition() {
    if (!_ecoBound && !_ticker.isActive) {
      _watch.reset();
      _clock.advance(0, widget.positionMs.value, playing: false);
      _publish();
    }
    _syncDriver();
  }

  /// 驱动源的唯一收口：省电模式挂共享 60fps 节拍，否则用满帧 Ticker；
  /// 暂停、不可见、整行唱完时都不产帧。
  void _syncDriver() {
    final bool wanted =
        widget.playing && _visible && widget.positionMs.value < _endMs;
    final bool eco = wanted && LyricPreferences.instance.ecoMode;
    final bool full = wanted && !eco;
    if (wanted && !_ecoBound && !_ticker.isActive) _watch.reset();
    if (eco != _ecoBound) {
      _ecoBound = eco;
      eco
          ? PlayerFrameDriver.instance.addListener(_tick)
          : PlayerFrameDriver.instance.removeListener(_tick);
    }
    if (full != _ticker.isActive) full ? _ticker.start() : _ticker.stop();
  }

  void _tick() {
    if (!mounted) return;
    // 用真实间隔而非名义步长；挂起恢复后的长间隔不外推
    final double dt = math.min(_watch.elapsedMicroseconds / 1e6, 0.1);
    _watch.reset();
    _clock.advance(dt, widget.positionMs.value, playing: widget.playing);
    _publish();
  }

  void _publish() => _timeMs.value = _clock.ms;

  @override
  Widget build(BuildContext context) {
    final LyricPreferences prefs = LyricPreferences.instance;
    return KaraokePaint(
      words: widget.words,
      chars: widget.chars,
      colors: widget.colors,
      time: _timeMs,
      fontSize: widget.fontSize,
      glowThresholdMs: widget.glowThresholdMs,
      glowIntensity: prefs.glowIntensity,
      charScale: prefs.useGlowCharScale,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      child: widget.child,
    );
  }
}

/// 行唱完后，光前沿继续外推、让行末字完成过渡的时长。
const double kKaraokeTailMs = 400;

/// [Md3KaraokeLine] 的渲染层配置。
class KaraokePaint extends SingleChildRenderObjectWidget {
  const KaraokePaint({
    super.key,
    required this.words,
    required this.chars,
    required this.colors,
    required this.time,
    required this.fontSize,
    required this.glowThresholdMs,
    required this.glowIntensity,
    required this.charScale,
    required this.devicePixelRatio,
    required super.child,
  });

  final List<LyricWord> words;
  final List<KaraokeChar> chars;
  final KaraokeColors colors;
  final ValueListenable<double> time;
  final double fontSize;
  final int glowThresholdMs;
  final double glowIntensity;
  final bool charScale;
  final double devicePixelRatio;

  @override
  RenderKaraokeLine createRenderObject(BuildContext context) =>
      RenderKaraokeLine(this);

  @override
  void updateRenderObject(BuildContext context, RenderKaraokeLine renderObject) {
    renderObject.config = this;
  }
}

/// 一个字符的排版盒。
class _CharBox {
  _CharBox(this.char, this.rect);

  final KaraokeChar char;
  final Rect rect;
}

/// 单字图：[box] 为字符盒在图内的位置（逻辑像素），[ratio] 为烘焙像素密度。
class _CharSprite {
  _CharSprite(this.image, this.box, this.ratio);

  final ui.Image image;
  final Rect box;
  final double ratio;
}

/// 一个视觉行：字符盒 + 用于推进光前沿的时间节点。
class _Row {
  final List<_CharBox> boxes = <_CharBox>[];

  /// (x, 开始, x, 结束)：同一字在本行内的连续区段，时间按宽度分摊。
  final List<({double x0, double x1, double t0, double t1})> spans = [];

  double get left => spans.first.x0;
  double get right => spans.last.x1;
  double top = double.infinity;
  double bottom = double.negativeInfinity;
}

/// 视觉行内 [timeMs] 时刻的光前沿 x：字内线性推进，字间停顿时停住。
///
/// 前沿行程两端各外扩半个过渡带，保证未开唱时全暗、唱完时全亮，且不会跳变。
@visibleForTesting
double karaokeFront(
  List<({double x0, double x1, double t0, double t1})> spans,
  double timeMs,
  double feather,
) {
  final double left = spans.first.x0;
  final double right = spans.last.x1;
  double x = left;
  for (final span in spans) {
    if (timeMs < span.t0) break;
    final double duration = span.t1 - span.t0;
    final double p = duration <= 0
        ? 1
        : ((timeMs - span.t0) / duration).clamp(0.0, 1.0);
    x = span.x0 + (span.x1 - span.x0) * p;
  }
  final double width = right - left;
  if (width <= 0) return timeMs >= spans.first.t0 ? right + feather : left;
  return left - feather / 2 + (x - left) / width * (width + feather);
}

class RenderKaraokeLine extends RenderProxyBox {
  RenderKaraokeLine(this._config) {
    _config.time.addListener(markNeedsPaint);
  }

  KaraokePaint _config;
  set config(KaraokePaint value) {
    final KaraokePaint old = _config;
    _config = value;
    if (old.time != value.time) {
      old.time.removeListener(markNeedsPaint);
      value.time.addListener(markNeedsPaint);
    }
    if (!identical(old.chars, value.chars) ||
        !identical(old.words, value.words) ||
        old.glowThresholdMs != value.glowThresholdMs ||
        (old.colors.glow == null) != (value.colors.glow == null) ||
        old.fontSize != value.fontSize ||
        old.devicePixelRatio != value.devicePixelRatio) {
      _invalidate();
    }
    markNeedsPaint();
  }

  final EmphasizeEffect _effect = EmphasizeEffect();
  List<_Row>? _rows;
  List<int> _charCounts = const <int>[];
  Set<int> _emphasized = const <int>{};

  /// 强调字的字形图与光晕图（按字符起点索引）。
  ///
  /// 按 [KaraokePaint.fontSize] 烘焙、绘制时缩放到实际字符盒，因此切行时的
  /// 字号动画（每帧重排版）不需要重新烘焙。字重与字体会改变字形本身，缩放
  /// 补不回来，变了必须重新烘焙（见 [_syncSpriteFace]），否则强调字会停在
  /// 切行前的细体，与同行其它字粗细不一。
  final Map<int, _CharSprite> _glyphSprites = {};
  final Map<int, _CharSprite> _glowSprites = {};
  Object? _spriteFace;

  /// 现有字形图所用的字重；尚未烘焙时为 null。
  @visibleForTesting
  FontWeight? get spriteWeightForTest =>
      _glyphSprites.isEmpty ? null : _spriteWeight;
  FontWeight? _spriteWeight;

  void _syncSpriteFace(RenderParagraph paragraph) {
    final TextStyle? style = paragraph.text.style;
    final Object face = (
      style?.fontWeight,
      style?.fontFamily,
      style?.fontStyle,
      Object.hashAll(style?.fontFamilyFallback ?? const <String>[]),
      Object.hashAll(style?.fontVariations ?? const <ui.FontVariation>[]),
    );
    if (face == _spriteFace) return;
    _spriteFace = face;
    _spriteWeight = style?.fontWeight;
    _disposeSprites();
  }

  void _invalidate() {
    _rows = null;
    _disposeSprites();
  }

  void _disposeSprites() {
    for (final sprite in <_CharSprite>[
      ..._glyphSprites.values,
      ..._glowSprites.values,
    ]) {
      sprite.image.dispose();
    }
    _glyphSprites.clear();
    _glowSprites.clear();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void performLayout() {
    super.performLayout();
    _rows = null;
  }

  @override
  void detach() {
    _invalidate();
    super.detach();
  }

  @override
  void dispose() {
    _config.time.removeListener(markNeedsPaint);
    _invalidate();
    super.dispose();
  }

  RenderParagraph? get _paragraph {
    RenderObject? node = child;
    while (node != null && node is! RenderParagraph) {
      node = node is RenderProxyBox ? node.child : null;
    }
    return node as RenderParagraph?;
  }

  /// 逐字符取盒并按视觉行分组。含 RTL 时返回空表（调用方退回整行着色）。
  List<_Row> _buildRows(RenderParagraph paragraph) {
    final List<_Row> rows = <_Row>[];
    for (final KaraokeChar char in _config.chars) {
      final List<TextBox> boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: char.start, extentOffset: char.end),
      );
      if (boxes.isEmpty) continue;
      if (boxes.any((b) => b.direction == TextDirection.rtl)) return const [];
      Rect rect = boxes.first.toRect();
      for (final TextBox box in boxes.skip(1)) {
        rect = rect.expandToInclude(box.toRect());
      }
      if (rows.isEmpty || rect.center.dy > rows.last.bottom) rows.add(_Row());
      final _Row row = rows.last;
      row.boxes.add(_CharBox(char, rect));
      row.top = math.min(row.top, rect.top);
      row.bottom = math.max(row.bottom, rect.bottom);
    }

    final List<double> widths = List<double>.filled(_config.words.length, 0);
    final List<int> counts = List<int>.filled(_config.words.length, 0);
    for (final _Row row in rows) {
      for (final _CharBox box in row.boxes) {
        widths[box.char.wordIndex] += box.rect.width;
        counts[box.char.wordIndex]++;
      }
    }
    final List<double> consumed = List<double>.filled(widths.length, 0);
    for (final _Row row in rows) {
      int i = 0;
      while (i < row.boxes.length) {
        final int w = row.boxes[i].char.wordIndex;
        final double x0 = row.boxes[i].rect.left;
        double x1 = x0;
        final double from = consumed[w];
        for (; i < row.boxes.length && row.boxes[i].char.wordIndex == w; i++) {
          x1 = math.max(x1, row.boxes[i].rect.right);
          consumed[w] += row.boxes[i].rect.width;
        }
        final LyricWord word = _config.words[w];
        final double total = widths[w] <= 0 ? 1 : widths[w];
        row.spans.add((
          x0: x0,
          x1: x1,
          t0: word.startTime + word.duration * from / total,
          t1: word.startTime + word.duration * consumed[w] / total,
        ));
      }
    }
    _charCounts = counts;
    _emphasized = <int>{
      if (_config.colors.glow != null)
        for (int i = 0; i < _config.words.length; i++)
          if (EmphasizeEffect.shouldEmphasize(
            _config.words[i],
            thresholdMs: _config.glowThresholdMs,
          ))
            i,
    };
    return rows;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderParagraph? paragraph = _paragraph;
    if (paragraph == null || size.isEmpty) {
      super.paint(context, offset);
      return;
    }
    final List<_Row> rows = _rows ??= _buildRows(paragraph);
    if (rows.isEmpty) {
      super.paint(context, offset);
      return;
    }

    _syncSpriteFace(paragraph);
    final double time = _config.time.value;
    final List<(_CharBox, EmphasizeState)> lifted = _liftedChars(rows, time);
    // paintChild 可能更换 context.canvas（子树含合成层时）；这里子树是纯文字，
    // 不会发生，但仍每次从 context 取 canvas。
    if (_config.colors.glow != null) {
      for (final (box, state) in lifted) {
        _paintGlow(context.canvas, offset, paragraph, box, state);
      }
    }

    // 先铺颜色，再用文字的 alpha 裁出字形：颜色层可含任意渐变与半透明，
    // 且不依赖 srcIn 在小矩形上的裁剪行为。
    final double pad = _config.fontSize * 0.4;
    final Rect bounds = (offset & size).inflate(pad);
    context.canvas.saveLayer(bounds, Paint());
    context.canvas.translate(offset.dx, offset.dy);
    _paintColorField(context.canvas, rows, time, pad);
    context.canvas.translate(-offset.dx, -offset.dy);
    context.canvas.saveLayer(bounds, Paint()..blendMode = BlendMode.dstIn);
    if (lifted.isEmpty) {
      context.paintChild(child!, offset);
    } else {
      context.canvas.save();
      for (final (box, _) in lifted) {
        context.canvas.clipRect(
          box.rect.shift(offset),
          clipOp: ui.ClipOp.difference,
        );
      }
      context.paintChild(child!, offset);
      context.canvas.restore();
      for (final (box, state) in lifted) {
        _paintSprite(
          context.canvas,
          offset,
          box,
          state,
          _glyphSprites[box.char.start] ??= _bake(paragraph, box, glow: false),
          _spritePaint,
        );
      }
    }
    context.canvas.restore();
    context.canvas.restore();
  }

  final Paint _spritePaint = Paint()..filterQuality = FilterQuality.medium;

  /// 此刻正在上浮 / 缩放的强调字符；其余时候强调字就是普通文字。
  ///
  /// 与 AM 歌词同一做法：文字的垂直位置会被贴齐到整像素，直接移动文字会一格
  /// 一格跳，所以只在移动期间换成字形图。
  List<(_CharBox, EmphasizeState)> _liftedChars(List<_Row> rows, double time) {
    if (_emphasized.isEmpty) return const [];
    final List<(_CharBox, EmphasizeState)> out = [];
    for (final _Row row in rows) {
      for (final _CharBox box in row.boxes) {
        final int w = box.char.wordIndex;
        if (!_emphasized.contains(w)) continue;
        final EmphasizeState state = _effect.computeState(
          word: _config.words[w],
          currentTimeMs: time.round(),
          isLastWord: w == _config.words.length - 1,
          wordIndex: box.char.indexInWord,
          anchorCharCount: _charCounts[w],
          charScaleEnabled: _config.charScale,
        );
        if (state != EmphasizeState.idle) out.add((box, state));
      }
    }
    return out;
  }

  void _applyLift(Canvas canvas, Rect rect, EmphasizeState state) {
    final double em = _config.fontSize;
    canvas.translate(
      rect.center.dx + state.offsetXEm * em,
      rect.center.dy + (state.offsetYEm + state.floatYEm) * em,
    );
    canvas.scale(state.scale);
    canvas.translate(-rect.center.dx, -rect.center.dy);
  }

  void _paintColorField(
    Canvas canvas,
    List<_Row> rows,
    double time,
    double pad,
  ) {
    final KaraokeColors colors = _config.colors;
    final double em = _config.fontSize;
    final double feather = sweepFeather(
      fontSize: em,
      rowHeightFactor: 1.4,
      wordWidth: 0,
      wordDuration: Duration.zero,
    );
    for (int i = 0; i < rows.length; i++) {
      final _Row row = rows[i];
      final double top = i == 0 ? -pad : (rows[i - 1].bottom + row.top) / 2;
      final double bottom = i == rows.length - 1
          ? size.height + pad
          : (row.bottom + rows[i + 1].top) / 2;
      double front = karaokeFront(row.spans, time, feather);
      final Color? accent = colors.accent;
      final List<(double, Color)> stops;
      if (accent == null) {
        stops = <(double, Color)>[
          (front - feather / 2, colors.sung),
          (front + feather / 2, colors.unsung),
        ];
      } else {
        // 光前沿处为取色原色，向后约 1.6em 过渡到已播色；行唱完后前沿继续
        // 外推，否则行末字会永远停在取色上。
        final double tail = em * 1.6 + feather;
        front += tail *
            ((time - row.spans.last.t1) / kKaraokeTailMs).clamp(0.0, 1.0);
        stops = <(double, Color)>[
          (front - feather / 2 - em * 1.6, colors.sung),
          (front - feather / 2, accent),
          (front + feather / 2, colors.unsung),
        ];
      }
      _paintStops(canvas, -pad, size.width + pad, top, bottom, stops);
    }
  }

  /// 每段渐变的最大宽度：Impeller 的宽渐变在部分 Android GPU 上会断成色带
  /// （见 `splitGradientStops`），超宽时拆段。
  static const double _maxGradientPx = 200;

  static void _paintStops(
    Canvas canvas,
    double left,
    double right,
    double top,
    double bottom,
    List<(double, Color)> stops,
  ) {
    final Paint paint = Paint()..isAntiAlias = false;
    void solid(double a, double b, Color color) {
      if (b <= a) return;
      paint
        ..shader = null
        ..color = color;
      canvas.drawRect(Rect.fromLTRB(a, top, b, bottom), paint);
    }

    solid(left, math.min(right, stops.first.$1), stops.first.$2);
    for (int i = 0; i + 1 < stops.length; i++) {
      final (double x0, Color c0) = stops[i];
      final (double x1, Color c1) = stops[i + 1];
      final int parts = math.max(1, ((x1 - x0) / _maxGradientPx).ceil());
      for (int p = 0; p < parts; p++) {
        final double a = x0 + (x1 - x0) * p / parts;
        final double b = x0 + (x1 - x0) * (p + 1) / parts;
        final double ca = math.max(a, left);
        final double cb = math.min(b, right);
        if (cb <= ca) continue;
        paint
          ..color = const Color(0xFFFFFFFF)
          ..shader = ui.Gradient.linear(Offset(a, 0), Offset(b, 0), <Color>[
            Color.lerp(c0, c1, p / parts)!,
            Color.lerp(c0, c1, (p + 1) / parts)!,
          ]);
        canvas.drawRect(Rect.fromLTRB(ca, top, cb, bottom), paint);
      }
    }
    solid(math.max(left, stops.last.$1), right, stops.last.$2);
  }

  /// 光晕剖面（sigma em, 权重），与 AM 歌词同口径：紧层贴笔画、松层扩散。
  static const List<(double, double)> _glowProfile = <(double, double)>[
    (0.28, 0.20),
    (0.14, 0.45),
    (0.07, 1.00),
  ];

  void _paintGlow(
    Canvas canvas,
    Offset offset,
    RenderParagraph paragraph,
    _CharBox box,
    EmphasizeState state,
  ) {
    final double alpha = (state.glowLevel * _config.glowIntensity).clamp(
      0.0,
      1.0,
    );
    if (alpha <= 0.01) return;
    final Color glow = _config.colors.glow!;
    _paintSprite(
      canvas,
      offset,
      box,
      state,
      _glowSprites[box.char.start] ??= _bake(paragraph, box, glow: true),
      Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = ColorFilter.mode(
          glow.withValues(alpha: glow.a * alpha),
          BlendMode.srcIn,
        ),
    );
  }

  /// 把图贴到字符盒上：图内 [_CharSprite.box] 对齐字符盒，再套用上浮变换。
  void _paintSprite(
    Canvas canvas,
    Offset offset,
    _CharBox box,
    EmphasizeState state,
    _CharSprite sprite,
    Paint paint,
  ) {
    final Rect rect = box.rect.shift(offset);
    final double scale = sprite.box.height <= 0
        ? 1
        : rect.height / sprite.box.height;
    canvas.save();
    _applyLift(canvas, rect, state);
    canvas.drawImageRect(
      sprite.image,
      Offset.zero &
          Size(sprite.image.width.toDouble(), sprite.image.height.toDouble()),
      (rect.topLeft - sprite.box.topLeft * scale) &
          Size(
            sprite.image.width / sprite.ratio * scale,
            sprite.image.height / sprite.ratio * scale,
          ),
      paint,
    );
    canvas.restore();
  }

  /// 烘焙单字：[glow] 为光晕（只模糊一次，之后每帧只改颜色与透明度），否则为
  /// 清晰字形（按屏幕像素密度烘焙，并为最大 1.2 倍缩放留余量）。
  _CharSprite _bake(
    RenderParagraph paragraph,
    _CharBox box, {
    required bool glow,
  }) {
    final double em = _config.fontSize;
    final double pad = em * (glow ? _glowProfile.first.$1 * 3 : 0.4);
    final double ratio = glow
        ? _config.devicePixelRatio.clamp(1.0, 2.0)
        : _config.devicePixelRatio.clamp(1.0, 4.0) * 1.2;
    final String text = paragraph.text.toPlainText().substring(
      box.char.start,
      box.char.end,
    );
    final TextPainter painter = TextPainter(
      text: TextSpan(
        text: text,
        style: (paragraph.text.style ?? const TextStyle()).copyWith(
          color: const Color(0xFFFFFFFF),
          fontSize: em,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: paragraph.textScaler,
    )..layout();
    // 与段落里的字符盒同口径（tight），两者对齐即字形重合
    final List<TextBox> own = painter.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    final Rect glyph = own.isEmpty
        ? Offset.zero & painter.size
        : own.first.toRect();
    final Size spriteSize = Size(
      glyph.width + pad * 2,
      glyph.height + pad * 2,
    );
    final Offset origin = Offset(pad, pad) - glyph.topLeft;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder)..scale(ratio);
    if (!glow) {
      painter.paint(canvas, origin);
    } else {
      for (final (double sigma, double weight) in _glowProfile) {
        canvas.saveLayer(
          Offset.zero & spriteSize,
          Paint()
            ..color = Color.fromRGBO(255, 255, 255, weight)
            ..imageFilter = ui.ImageFilter.blur(
              sigmaX: sigma * em,
              sigmaY: sigma * em,
              tileMode: TileMode.decal,
            ),
        );
        painter.paint(canvas, origin);
        canvas.restore();
      }
    }
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = picture.toImageSync(
      math.max(1, (spriteSize.width * ratio).ceil()),
      math.max(1, (spriteSize.height * ratio).ceil()),
    );
    picture.dispose();
    painter.dispose();
    return _CharSprite(image, Offset(pad, pad) & glyph.size, ratio);
  }
}
