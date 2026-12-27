/// 整行降级渲染器（用于 LRC 与纯文本，无逐字时间戳；亦用于非当前行的 KRC 行）
///
/// 参照 spec.md "Requirement: 逐字 mask alpha 渲染" 中"非当前行渲染"场景与
/// tasks.md Task 10 实现。启用整行模式的场景：
/// - hasWordTiming=false 的行（LRC/纯文本）：始终用本类
/// - hasWordTiming=true 的非当前行（KRC）：用本类降级渲染（性能优化）
///
/// 渲染规则：
/// - 当前行（isActive）：整行 alpha = dynamicBrightAlpha（默认随 scale 0.2~1.0）
/// - 非当前行：整行 alpha = dynamicDarkAlpha（默认随 scale 0.2~0.4，SOLID 模式）
/// - 行内无 mask 渐变，整行使用同一 alpha
/// - 行切换通过指数衰减实现淡入淡出过渡（变亮 ATTACK_SPEED=50，变暗 RELEASE_SPEED=7）
///
/// 两档满 factor 目标分别由「已播歌词透明度」/「未播歌词透明度」调节。
///
/// 与 [WordRenderer] 的关系：
/// - [WordRenderer] 处理当前行 + hasWordTiming=true 的逐字模式（有 mask 渐变 + 上浮）
/// - 本类处理 hasWordTiming=false 的行 + 非当前行的 KRC 行（无 mask 渐变）
/// - 上层 AppleLyricsView 根据 isActive 与 hasWordTiming 调度使用哪个 renderer
/// - 非当前行不需要逐字渐变，用本类每帧只 1 次 layout，大幅降低 CPU
///
/// 本类不是 Widget，是核心绘制逻辑类，由外部 CustomPainter 调用 [paintLine]。
/// 动画驱动由外部 AnimationController + Ticker 调用 [tick] 实现。
library;

import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/widgets.dart';

import '../layout/duet_layout.dart';
import '../layout/lyric_layout.dart';
import '../layout/lyric_preferences.dart';
import '../layout/lyric_ruby_layout.dart';
import 'package:kupod_musicdisk/core/utils/lyric_wrap_plan.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/aux_text_image.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';

/// 整行降级渲染器。
///
/// 持有当前 isActive 状态与单一 [_currentAlpha] 值（整行共用一个 alpha），
/// 通过 [tick] 推进指数衰减动画，通过 [paintLine] 用当前 alpha 绘制白色文本。
class LineRenderer {
  LineRenderer();

  // ============== 内部状态 ==============

  /// 当前是否为当前行（高亮）。默认 false（SOLID 暗态）。
  bool _isActive = false;

  /// 当前整行 alpha 值。初始为暗态渐隐基线（默认 0.2，随偏好变化）。
  double _currentAlpha = LyricLayout.darkAlphaFor(0.0);

  /// 目标 alpha 值。默认 isActive=true 时 1.0，false 时 0.2。
  double _targetAlpha = LyricLayout.darkAlphaFor(0.0);

  /// 该行的**档位 alpha**（不含模糊淡出、不含退场淡出）。
  ///
  /// 由「当前行亮态 / 未播暗态 / 上方已播行」三个档位之一决定，反映用户在
  /// 「已播 / 未播歌词透明度」里的设置。副行 alpha 以它为基准（乘
  /// [LyricLayout.translationOpacity]），于是调透明度滑块时副行跟着变。
  ///
  /// 刻意不用 [_currentAlpha]：那个值含 `(1 - blurFade)`，而副行模糊图是异步
  /// 烘焙的，就绪前需要清晰层单独撑住副行；若副行也乘模糊淡出，切行瞬间会
  /// 「整行闪空」。
  double _auxBaseAlpha = LyricLayout.darkAlphaFor(0.0);

  /// v3 优化：alpha 是否已收敛到 target（最近一次 tick 中 alpha 变化 < 1e-6）。
  /// 用于 AppleLyricsView 判断是否可以停止 Ticker。
  bool _isConverged = true;

  /// 是否正处于"退场淡出"中（由 [beginExitFadeFrom] 置位，收敛后自动清除）。
  bool _isExitFading = false;

  /// 本次退场淡出的实际速率（/s）。
  ///
  /// 由 [beginExitFadeFrom] 的 [rate] 参数注入（按该行歌词时长动态计算，
  /// 快歌更快淡完、慢歌最多 1s），缺省回退到 [_exitFadeSpeed]。
  double _exitRate = _exitFadeSpeed;

  /// 退场淡出速度（缺省，按耗时 1s 反推）。
  ///
  /// 按「从退场初值衰减到 alphaEpsilon(0.001) 并吸附」耗时 1.0s 反推：
  /// α₀≈0.8 时 r = ln(0.8/0.001)/1.0 = ln(800) ≈ 6.7。
  /// 实际值由调用方按歌词行时长动态覆盖（见 [_exitRate]）。
  static const double _exitFadeSpeed = 6.7;

  /// 复用的 TextPainter 实例（避免每帧创建对象）。
  ///
  /// **性能优化**：之前每帧 paintLine 都创建新 TextPainter + GC，
  /// 现在复用实例，只重新 set text + layout（alpha 变了需要重新 layout）。
  final TextPainter _painter = TextPainter(textDirection: TextDirection.ltr);

  /// 翻译副行专用 TextPainter（与主文本分离，避免复用 _painter 导致
  /// v4 缓存校验失效——主文本在 alpha 未变时会跳过 set text，若 _painter
  /// 被翻译副行改写过，下次主文本绘制会错误地画出翻译文本）。
  final TextPainter _translationPainter = TextPainter(
    textDirection: TextDirection.ltr,
  );

  /// 最近一次多行绘制时的视觉行数（0 表示上次为单行/未多行）。
  ///
  /// 翻译副行定位需要"压缩后的主文本高度"（与 measureLineHeight 一致：
  /// `mainLineHeight + (rowCount-1)*mainLineHeight*0.8`），而 TextPainter 整行
  /// 高度是完整行高（每行 ≈ mainLineHeight），两者不一致会导致多行歌词的
  /// 翻译副行向下偏移而与下一行歌词重叠——因此用该行数反推压缩高度。
  int _lastMultiLineRowCount = 0;

  // ============== 副行（翻译/罗马音）布局缓存守卫 ==============
  //
  // 副行同样逐帧重绘，此前每次无条件 set text + layout。以下字段全等且计划未变
  // 时跳过重排，直接复用上一帧段落。键**不含** translationExpand/translationExiting
  // ——副行翻转只是 _paintTranslation 的 canvas.transform，与排版正交。
  LyricWrapPlan? _lastAuxPlan;

  /// 翻转期间跳过副行重排后置位：下一帧一旦回到文字路径就强制重排，
  /// 避免用翻转前残留的段落画出旧文本 / 旧字重。
  bool _auxLayoutStale = false;

  /// 翻转期把预栅格化副行图当作纹理绘制（透视投影走 GPU，不再逐帧画字形路径）。
  final Paint _auxImagePaint = Paint()..filterQuality = FilterQuality.low;

  /// 仅测试：走「图像翻转路径」的绘制次数（验证翻转期不再逐帧画文字）。
  @visibleForTesting
  static int debugFlipImageDraws = 0;

  double _lastAuxTextAlpha = -1;
  double _lastAuxFontSize = -1;
  double _lastAuxMaxWidth = -1;
  double _lastAuxLineHeight = -1;
  FontWeight _lastAuxWeight = FontWeight.normal;
  String? _lastAuxFamily;
  int _lastAuxColorValue = -1;
  DuetAlignment _lastAuxAlignment = DuetAlignment.defaultAlign;
  bool _lastAuxSoftEdge = false;

  /// 翻译副行展开进度（0→1 副行"长出"，1→0 收回）。由 AppleLyricsView 注入。
  ///
  /// 逐行注入：无论当前行、未播行还是退场的已播行，都取该行自己的进度
  /// （`AppleLyricsView._auxProgress[i]`）。「副行范围」为「所有行」时，
  /// 视口内每一行都会拿到非 0 值；「已播行除外」时已播行的进度会平滑回落到 0。
  /// 默认 0：未注入时副行位于隐藏位（配合 fade=0 不绘制）。
  double translationExpand = 0.0;

  /// 翻译副行显隐 alpha 进度（0→1 渐显，1→0 渐隐）。由 AppleLyricsView 注入。
  ///
  /// 与 [translationExpand] 同值注入（alpha 与位置同进度，淡入淡出贯穿整个
  /// 过渡时长，速率随行时长自适应）。
  double translationFade = 0.0;

  /// 副行是否处于**出场**阶段（进度正在下降的行）。由 AppleLyricsView 注入。
  ///
  /// 决定翻转绕哪条锚线、往哪个方向转（见 [LyricLayout.sublineFlipAngle]）：
  /// - false（进度上升 / 静止）：绕副行底边，从下翻转出现；
  /// - true（进度下降）：绕副行顶边，向上翻转消失。
  /// 判据是「该行目标 < 当前进度」，因此「已播行除外」下每切一句，上一行的
  /// 副行都会走一次出场翻转。
  bool translationExiting = false;

  /// 是否使用「淡入」无翻转出入场（渐显 + 槽位展开）。
  ///
  /// 由 AppleLyricsView 按偏好注入；默认 false 保持直调渲染器时的日历翻转。
  /// 为 true 时跳过 [LyricLayout.sublineFlipAngle]，不做 3D 透视变换；位置与
  /// alpha 仍由 [translationExpand] / [translationFade] 驱动，多行翻译不越槽。
  bool translationReveal = false;

  /// 逐字音译带展开进度（0→1）。由 AppleLyricsView 注入：当前行入场展开，
  /// **退场行反向收起**（与行高动画叠加同口径——此前退场行不画带，切行后
  /// 罗马音直接消失，真机反馈）。默认 1.0：直调 paintLine 的既有测试路径
  /// 保持历史行为。
  double pronProgress = 1.0;

  /// 音译带清晰层的可见系数（由 AppleLyricsView 逐帧注入）。
  ///
  /// 当前行与退场收起中的行恒为 1——带的淡出完全由 [pronProgress] 独占驱动，
  /// 不再被主行 blurFade 吞掉（真机「切下一行罗马音直接消失、没有收起
  /// 动画」）；其余非当前行维持 `1 - blurFade`，仍由模糊层覆盖。
  /// 默认 1.0：直调 paintLine 的既有测试路径保持历史行为。
  double pronClearFade = 1.0;

  /// v4 优化：上次 set text + layout 时的 alpha。
  /// 仅在 alpha 变化 > 0.001 时才 set text + layout，避免每帧 N 次 layout。
  /// LineRenderer 每行独立实例（`Map<int, LineRenderer>`），无 v3 共享 painter bug 风险。
  double _lastSetAlpha = -1;

  /// v4 优化：上次 set text + layout 时的 maxWidth。
  /// maxWidth 变化时也需重新 layout（视口宽度变化导致换行变化）。
  double _lastSetMaxWidth = -1;

  /// 上次 set text 时的文字颜色值。
  /// 主题切换时 textColorValue 变化，需强制重建 TextSpan。
  int _lastTextColorValue = -1;

  /// v4 优化：上次 set text + layout 时的行高系数。
  ///
  /// 行间距（`LyricLayout.lineHeight`）变化时也必须重新 set text + layout：
  /// TextStyle.height 决定字形在行盒内的垂直位置，缓存命中会停留在旧行高上，
  /// 表现为"调行间距不刷新"。
  double _lastSetLineHeight = -1;

  /// 上次 set text 时使用的字重。字重变化时需强制重建 TextSpan。
  FontWeight _lastFontWeight = FontWeight.normal;

  /// 上次 set text 时的字体柔边开关。切换时需强制重建 TextSpan（样式带/不带
  /// MaskFilter 是两份不同的 Span）。
  bool _lastSoftEdge = false;

  /// 行级文字颜色覆盖（ARGB int）；null 表示回退 [LyricLayout.textColorValue]。
  ///
  /// **不再按 [_isActive] 门控**：调用方（AppleLyricsView）决定哪些行需要
  /// 覆盖——当前行用高亮色，开启「上方行使用已播颜色」后上方已播行也传同一个
  /// 颜色。这样本渲染器只负责「有覆盖就用覆盖」，不重复判断行位置。
  int? _activeColorValue;

  /// 当前绑定的 LyricLine 引用。
  ///
  /// 用于检测 line 切换（如 useDuetLayout 切换后 _cleanedLines 重建为新对象），
  /// 触发强制 set text + layout，避免 _painter 缓存旧文本（带「男：」前缀）
  /// 导致 _painter.width 错误、alignment 计算偏移。
  LyricLine? _boundLine;

  /// 上次绘制时使用的对齐方式。alignment 变化时强制重建（避免缓存不一致）。
  DuetAlignment _lastAlignment = DuetAlignment.defaultAlign;

  /// 折行绘制的「每视觉行槽位」（复用 TextPainter，避免每帧重新 shaping）。
  ///
  /// 折行行是"稳态逐帧重绘但文本/行盒/样式不变"的场景，单行分支已有 alpha
  /// 缓存（见 paintLine），多行分支此前缺失 → 每次绘制都对每视觉行重新 layout。
  /// 槽位数 = 历史最长行的视觉行数（个位数），无需淘汰；随 reset/dispose 释放。
  final List<_RowSlot> _rowSlots = <_RowSlot>[];

  /// 折行布局次数（供回归测试断言缓存命中；正常帧不应增长）。
  @visibleForTesting
  int debugRowLayoutCount = 0;

  // ============== setLineState 输入缓存 ==============
  //
  // 播放稳态下（无用户交互、无 blurFade 变化），每帧都调用 setLineState 但
  // isActive/scale/blurFade/blurActive 四个输入其实都没变，dynamicDark/dynamicBright
  // 公式重算纯属浪费。缓存这四个输入，全相等时直接早退，跳过 ~5 次浮点运算 +
  // target 比较 + _isConverged 重置判断。每帧 30 行 × 120Hz = 3600 次/秒无意义计算。

  bool _lastIsActive = false;
  double _lastScale = double.nan;
  double _lastBlurFade = double.nan;
  bool _lastBlurActive = false;
  int? _lastActiveColorValue;
  // 透明度偏好也参与早退判定：稳态下拖滑块改变偏好时必须重算 targetAlpha，
  // 否则 5 个原始输入全等会持续早退，用户看不到任何变化。
  double _lastPlayedOpacity = -1;
  double _lastUnplayedOpacity = -1;
  // 上方已播行使用独立 alpha（见 LyricLayout.aboveLineAlpha），同样参与早退判定
  bool _lastIsAboveCurrent = false;
  // 按行距渐隐附加倍率（当前行 / 开关关闭时恒为 1.0），参与早退判定
  double _lastDistanceOpacityScale = 1.0;
  double _distanceOpacityScale = 1.0;

  // ============== 非当前行整行预栅格图（P1-2） ==============
  //
  // 逐字播放时整个歌词层每帧重绘，非当前行内容不变，但 canvas.scale(0.85)
  // 会让字形在本帧重新栅格化（raster 线程的主要成本）。稳态（alpha 收敛、
  // 无副行、单行）时改用整行图 blit：光栅化从「每帧」降为「切行/样式变化一次」。
  ui.Image? _staticImage;
  String? _staticSig;
  bool _staticBaking = false;
  bool _staticUnavailable = false;
  double _staticLogicalW = 0;
  double _staticLogicalH = 0;
  double _staticPadX = 0;
  double _staticPadY = 0;
  /// 整行图在视口中的绘制左上角 x（含对齐，不含 pad）。
  ///
  /// 烘焙图只截取文字本身（textW + 2pad），居中/置右时文字起点不在 0，
  /// 必须把对齐后的 x 一并记下，绘制时用 `_staticX - pad` 定位；
  /// 旧实现固定用 `offset.dx - pad`，导致居中/置右的整行图被图片右缘裁掉。
  double _staticX = 0;
  final Paint _staticPaint = Paint();

  /// 屏幕像素比，由上层在创建 renderer 时注入（用于整行图分辨率）。
  double devicePixelRatio = 1.0;

  /// 整行图烘焙完成回调：上层用它触发一次歌词层重绘。
  VoidCallback? onStaticImageReady;

  /// 释放整行图缓存（切歌/不可见时调用）。
  void invalidateStaticImage() {
    _staticImage?.dispose();
    _staticImage = null;
    _staticSig = null;
    _staticUnavailable = false;
    _staticBaking = false;
  }

  /// 尝试用整行预栅格图绘制主文本。
  ///
  /// 仅适用于 **非当前行 + 无副行 + 单行 + 稳态**：当前行有逐字渐变，副行有
  /// 翻转/展开动画，多行有逐行对齐，都不走图片路径。
  ///
  /// 返回 true 表示已绘制（调用方跳过文字路径）；false 表示需要回退。
  bool tryPaintLineStatic(
    Canvas canvas,
    Offset offset,
    LyricLine line,
    double fontSize, {
    double maxWidth = double.infinity,
    DuetAlignment alignment = DuetAlignment.defaultAlign,
    double viewportWidth = 0,
    LyricWrapPlan? wrapPlan,
    int? colorValue,
  }) {
    if (line.text.isEmpty || !_isConverged) return false;
    // P2-1：含注音的行不走整行预栅格图 —— 注音带要随正文一起下移并单独绘制，
    // 而图片路径把正文直接画在 offset.dy 且只烘焙正文，注音会缺失/错位。
    // 注音行数量很少（日语歌），回退文字路径的开销可以接受。
    if (LyricRubyLayout.lineHasRuby(line)) return false;
    final LyricWrapPlan plan =
        wrapPlan ??
        LyricWrapPlanner.forLine(
          line,
          LyricLayout.mainStyle(fontSize),
          maxWidth,
          balanced: LyricPreferences.instance.lineBalance,
        );
    if (plan.isMultiLine) return false;
    final int textColorValue = colorValue ?? LyricLayout.textColorValue;
    final String sig =
        '${line.text}|$fontSize|$maxWidth|$viewportWidth|${alignment.index}'
        '|${LyricLayout.fontWeight.value}|${LyricLayout.lineHeight}'
        '|${LyricLayout.fontFamily}|${LyricLayout.softEdgeAntiAlias}'
        '|${plan.rowCount}';
    final ui.Image? image = _staticImage;
    if (image == null || sig != _staticSig) {
      _maybeBakeStaticImage(
        line,
        fontSize,
        maxWidth: maxWidth,
        alignment: alignment,
        viewportWidth: viewportWidth,
        plan: plan,
        sig: sig,
        leftPadding: offset.dx,
      );
      return false;
    }
    _staticPaint.colorFilter = ColorFilter.mode(
      Color.fromRGBO(
        (textColorValue >> 16) & 0xFF,
        (textColorValue >> 8) & 0xFF,
        textColorValue & 0xFF,
        _currentAlpha.clamp(0.0, 1.0),
      ),
      BlendMode.srcIn,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(
        _staticX - _staticPadX,
        offset.dy - _staticPadY,
        _staticLogicalW,
        _staticLogicalH,
      ),
      _staticPaint,
    );
    return true;
  }

  void _maybeBakeStaticImage(
    LyricLine line,
    double fontSize, {
    required double maxWidth,
    required DuetAlignment alignment,
    required double viewportWidth,
    required LyricWrapPlan plan,
    required String sig,
    required double leftPadding,
  }) {
    if (_staticBaking || _staticUnavailable) return;
    if (devicePixelRatio <= 0 || viewportWidth <= 0) return;
    if (_staticImage != null) {
      _staticImage!.dispose();
      _staticImage = null;
    }
    _staticSig = sig;
    _staticBaking = true;
    unawaited(
      _bakeStaticImage(
        line,
        fontSize,
        maxWidth: maxWidth,
        alignment: alignment,
        viewportWidth: viewportWidth,
        plan: plan,
        sig: sig,
        leftPadding: leftPadding,
      ),
    );
  }

  Future<void> _bakeStaticImage(
    LyricLine line,
    double fontSize, {
    required double maxWidth,
    required DuetAlignment alignment,
    required double viewportWidth,
    required LyricWrapPlan plan,
    required String sig,
    required double leftPadding,
  }) async {
    try {
      final double rowH = LyricLayout.lineHeightForRows(
        fontSize * LyricLayout.lineHeight,
        plan.rowCount,
      );
      // 柔边/描边会超出字形盒，四周留一点余量。
      final double pad = fontSize * 0.25;
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: line.text,
          style: LyricLayout.paintStyle(
            color: const Color(0xFFFFFFFF),
            fontSize: fontSize,
            height: LyricLayout.lineHeight,
          ),
        ),
        textDirection: TextDirection.ltr,
      );
      // 已是单行计划（isMultiLine 提前返回），按自然宽度排版：若让 TextPainter
      // 再按 maxWidth 自行折行，多出的行会落到 rowH 之外被图片裁掉。
      painter.layout(maxWidth: double.infinity);
      final double textW = painter.width;
      final double logicalW = textW + pad * 2;
      final double logicalH = rowH + pad * 2;
      final double dpr = _staticBakeRatio(logicalW, logicalH);
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final Canvas bakeCanvas = Canvas(recorder);
      bakeCanvas.scale(dpr);
      // 图内文字固定从 pad 开始（图片只截文字本身）；对齐后的视口 x 单独记录，
      // 绘制时用 `_staticX - pad` 定位。旧实现把视口 x 直接画进小图，
      // 居中/置右时文字大半落在图外 → 真机「只显示一半」。
      _staticX = _alignX(alignment, leftPadding, textW, viewportWidth);
      painter.paint(bakeCanvas, Offset(pad, pad));
      painter.dispose();
      final ui.Image image = await recorder.endRecording().toImage(
        (logicalW * dpr).ceil().clamp(1, 8192),
        (logicalH * dpr).ceil().clamp(1, 8192),
      );
      if (!_staticBaking || _staticSig != sig) {
        image.dispose();
        return;
      }
      _staticImage?.dispose();
      _staticImage = image;
      _staticLogicalW = logicalW;
      _staticLogicalH = logicalH;
      _staticPadX = pad;
      _staticPadY = pad;
      onStaticImageReady?.call();
    } catch (_) {
      // 烘焙失败（极端尺寸/内存不足）时永久回退文字路径，避免每帧重试。
      _staticUnavailable = true;
    } finally {
      _staticBaking = false;
    }
  }

  /// 烘焙分辨率：按屏幕像素比，但限制单边像素不超过引擎纹理上限，
  /// 避免超宽行（平板横屏）被截断或分配失败。
  double _staticBakeRatio(double logicalW, double logicalH) {
    final double dpr = devicePixelRatio.clamp(1.0, 3.0);
    final double longest = max(logicalW, logicalH);
    if (longest <= 0) return dpr;
    return min(dpr, 8192.0 / longest);
  }

  // ============== 状态查询 ==============

  /// 当前 alpha（用于测试与外部协调）。
  double get currentAlpha => _currentAlpha;

  /// 当前是否为当前行。
  bool get isActive => _isActive;

  /// v3 优化：alpha 是否已收敛（最近一次 tick 无变化）。
  /// 用于 AppleLyricsView 判断是否可以停止 Ticker。
  bool get isConverged => _isConverged;

  /// 该行是否正在退场淡出。
  ///
  /// 模糊图已就绪时 painter 会跳过清晰层绘制（省电优化），但退场中的行
  /// 必须继续绘制，否则淡出被跳过、仍是硬切。
  bool get isExitFading => _isExitFading;

  /// 目标 alpha（用于测试断言）。
  @visibleForTesting
  double get targetAlpha => _targetAlpha;

  /// 该行的档位 alpha（不含模糊淡出 / 退场淡出）。
  ///
  /// 副行 alpha = 本值 × `translationOpacity` × 副行进度。用于断言
  /// 「拖动已播 / 未播歌词透明度时副行跟随」（旧实现固定 0.5，不跟随）。
  double get auxBaseAlpha => _auxBaseAlpha;

  /// 最近一次绘制实际解析出的文字颜色 ARGB（用于颜色回归断言）。
  ///
  /// 未绘制前为 -1；绘制后等于「覆盖色 ?? LyricLayout.textColorValue」。
  @visibleForTesting
  int get lastPaintedTextColorValue => _lastTextColorValue;

  // ============== 状态设置 ==============

  /// 设置当前行状态。
  ///
  /// [isActive] 为 true 时整行高亮（alpha 目标 dynamicBrightAlpha），
  /// 为 false 时整行 SOLID 暗态（alpha 目标 dynamicDarkAlpha）。
  /// [scale] 是行缩放，0.850（inactive）~1.0（active）。
  /// [blurFade] 控制非当前行透明度：1.0=透明（模糊图片覆盖），0.0=正常显示。
  /// [blurActive] 是否启用高斯模糊：false 时不降低非当前行透明度。
  /// [distanceOpacityScale] 为按行距渐隐附加倍率（当前行 / 开关关闭时恒为 1.0）。
  ///
  /// **v4 bug 修复**：检测 _targetAlpha 变化时重置 _isConverged=false。
  /// 之前 setLineState 修改 _targetAlpha 但不重置 _isConverged，
  /// 导致后续 tick 调用时 _isConverged=true（来自上次收敛）即便 target 已变也不会重新计算。
  void setLineState({
    required bool isActive,
    required double scale,
    double blurFade = 1.0,
    bool blurActive = true,
    int? activeColorValue,
    bool isAboveCurrent = false,
    double distanceOpacityScale = 1.0,
  }) {
    // 输入缓存早退：稳态下 9 个输入全相等 → 跳过 alpha 公式重算与 target 比较
    final double playedOpacity = LyricPreferences.instance.playedOpacity;
    final double unplayedOpacity = LyricPreferences.instance.unplayedOpacity;
    if (isActive == _lastIsActive &&
        scale == _lastScale &&
        blurFade == _lastBlurFade &&
        blurActive == _lastBlurActive &&
        activeColorValue == _lastActiveColorValue &&
        playedOpacity == _lastPlayedOpacity &&
        unplayedOpacity == _lastUnplayedOpacity &&
        isAboveCurrent == _lastIsAboveCurrent &&
        distanceOpacityScale == _lastDistanceOpacityScale) {
      return;
    }
    _lastIsActive = isActive;
    _lastScale = scale;
    _lastBlurFade = blurFade;
    _lastBlurActive = blurActive;
    _lastActiveColorValue = activeColorValue;
    _lastPlayedOpacity = playedOpacity;
    _lastUnplayedOpacity = unplayedOpacity;
    _lastIsAboveCurrent = isAboveCurrent;
    _lastDistanceOpacityScale = distanceOpacityScale;
    _distanceOpacityScale = distanceOpacityScale;

    _isActive = isActive;
    _activeColorValue = activeColorValue;
    final double factor = LyricLayout.factorFor(scale);
    // 上方已播行（开关开启时）用更高一档的暗态 alpha：非当前行 factor 恒 0，
    // 若沿用渐隐基线（0.2）会让已播色在细笔画上不可见，且与模糊层（有效 ~0.5）
    // 亮度断层，关闭模糊/滚动淡出时突兀。
    // 非当前行再乘按行距渐隐倍率；当前行距离为 0，倍率恒为 1.0。
    final double dynamicDark = (isAboveCurrent
            ? LyricLayout.aboveLineAlpha
            : LyricLayout.darkAlphaFor(factor)) *
        distanceOpacityScale;
    final double dynamicBright =
        LyricLayout.brightAlphaFor(factor) * distanceOpacityScale;
    // 副行基准：档位 alpha（不含下面的模糊淡出）
    _auxBaseAlpha = isActive ? dynamicBright : dynamicDark;
    // 非当前行 alpha = dynamicDark * (1 - blurFade)，blurActive=false 时不降低
    final double effectiveFade = blurActive ? blurFade : 0.0;
    final double newTargetAlpha = isActive
        ? dynamicBright
        : dynamicDark * (1.0 - effectiveFade);
    // v4 修复：target 变化时重置 _isConverged，让 tick 重新计算 alpha
    if ((newTargetAlpha - _targetAlpha).abs() > 1e-6) {
      _isConverged = false;
    }
    _targetAlpha = newTargetAlpha;
  }

  /// 行退场交接：把清晰层 alpha 接续到 [value] 并启动淡出。
  ///
  /// [rate] 为该行的实际淡出速率（/s），按歌词行时长动态计算
  /// （时长 = min(行时长×40%, 1s)）；缺省用 [_exitFadeSpeed]。
  ///
  /// 必须显式调用。某行作为当前行期间走的是 [WordRenderer]，本实例那一帧
  /// 根本没被调用过，其 `setLineState` 输入缓存认为"isActive 未变"而早退，
  /// `_targetAlpha` 停留在构造初值 0.2、`_currentAlpha` 停留在 0 →
  /// 明亮的当前歌词直接消失（硬切），没有可淡出的量。
  ///
  /// 这里同时把 `_lastScale` 置为 NaN 作废输入缓存，让下一次 `setLineState`
  /// 重新算出真实目标（开启高斯模糊时为 0）。
  void beginExitFadeFrom(double value, {double? rate}) {
    _exitRate = rate ?? _exitFadeSpeed;
    _currentAlpha = value;
    _isConverged = false;
    _isExitFading = true;
    _lastScale = double.nan;
  }

  // ============== 动画推进 ==============

  /// 推进动画。
  ///
  /// [dt] 距上一帧的时间间隔（秒）。
  /// 用指数衰减公式 `_currentAlpha += (_targetAlpha - _currentAlpha) * (1 - exp(-speed * dt))`
  /// 平滑过渡：变亮用 [LyricLayout.attackSpeed]（50.0），变暗用 [LyricLayout.releaseSpeed]（7.0）。
  /// 差值小于 [LyricLayout.alphaEpsilon]（0.001）时吸附到目标。
  ///
  /// **v4 优化**：isConverged=true 时早 return 跳过已收敛行的指数衰减计算。
  /// setLineState 检测 target 变化时会重置 _isConverged=false，确保 target 变化后能重新计算。
  void tick(double dt) {
    if (dt <= 0) return;
    if (_isConverged) return; // v4 优化：已收敛的行跳过 tick
    // 退场淡出走专用速率（可按行时长动态设置）；其余变亮用 ATTACK（快）、变暗用 RELEASE（慢）。
    //
    // 高斯模糊开启时清晰字「变暗」的实质是模糊层接管，必须比模糊层淡入更快：
    // RELEASE(7/s) 的长尾会让白字在模糊层已出现后仍残留数百毫秒，观感即
    // 「模糊层先发白、过一会儿才落到透明度偏好对应的正常色」。
    // 约 24/s（时间常数 ~42ms）与 [_clearLayerBlurFade] 的整形曲线配合。
    final double speed = _isExitFading
        ? _exitRate
        : (_targetAlpha >= _currentAlpha
              ? LyricLayout.attackSpeed
              : (_lastBlurActive ? 24.0 : LyricLayout.releaseSpeed));
    final double decay = 1.0 - exp(-speed * dt);
    double next = _currentAlpha + (_targetAlpha - _currentAlpha) * decay;
    // 阈值收敛：差值小于 alphaEpsilon 直接吸附到目标
    if ((next - _targetAlpha).abs() < LyricLayout.alphaEpsilon) {
      next = _targetAlpha;
      _isExitFading = false;
    }
    // v3 优化：跟踪 alpha 是否仍在变化（用于 AppleLyricsView 判断停止 Ticker）
    _isConverged = (next - _currentAlpha).abs() < 1e-6;
    _currentAlpha = next;
  }

  // ============== 绘制 ==============

  /// 绘制整行歌词。
  ///
  /// [offset] 是行起始绘制原点（leftPadding, y）。文字颜色固定白色 #FFFFFFFF，
  /// alpha 由 [_currentAlpha] 控制（整行同一 alpha，无 mask 渐变）。
  /// 使用复用的 [_painter] 实例测量整行宽度并绘制。
  ///
  /// [maxWidth] 为可用最大文字宽度，超出时 TextPainter 自动换行（默认不换行）。
  ///
  /// **对齐实现**：与 [WordRenderer] 一致采用 [_alignX] 显式计算文本起始 x
  /// 坐标。不依赖 [TextPainter.textAlign]，因为 textAlign 在某些场景下
  /// （缓存命中跳过 layout 时）可能不会重新生效，导致非当前行错位到左侧。
  /// 多行文本（自动换行）通过 [_paintMultiLineAligned] 按视觉行拆分，
  /// 每行独立应用 [_alignX] 计算对齐。
  ///
  /// **性能优化**：
  /// - 复用 [_painter] 实例，避免每帧创建 TextPainter 对象 + GC
  /// - **v4 优化**：alpha 变化 < 0.001 且 maxWidth 未变时跳过 set text + layout
  ///   （layout 结果与 alpha 无关，复用上次的 layout 结果直接 paint）
  void paintLine(
    Canvas canvas,
    Offset offset,
    LyricLine line,
    double fontSize, {
    double maxWidth = double.infinity,
    DuetAlignment alignment = DuetAlignment.defaultAlign,
    double viewportWidth = 0,
    LyricWrapPlan? wrapPlan,
    LyricWrapPlan? auxPlan,
    AuxTextImage? auxImage,
  }) {
    if (line.text.isEmpty) return;
    // 断点唯一来源：外部注入的计划；未注入时现场取同一份计划兜底。
    // 本方法内禁止再自行数行，否则与 measureLineHeight 岔开（重叠教训）。
    final bool balanced = LyricPreferences.instance.lineBalance;
    final LyricWrapPlan plan =
        wrapPlan ??
        LyricWrapPlanner.forLine(
          line,
          LyricLayout.mainStyle(fontSize),
          maxWidth,
          balanced: balanced,
        );
    // P2-1：注音带把正文整体下移；无注音时为 0（逐像素保持原行为）。
    final double rubyBand = LyricRubyLayout.bandHeightForLine(line, fontSize);
    // P2-2：逐字音译带（正文下方）。**不读 showTranslation 做立即短路**
    // （与翻译副行同口径）：关闭开关时进度动画衰减——若在此短路，关闭
    // 瞬间带直接消失无动画（真机反馈）。只认展开进度（退场行反向淡出）。
    final bool hasPronBand =
        LyricRubyLayout.lineHasPronunciation(line) &&
        pronProgress > 0.001;
    final Offset mainOffset = rubyBand > 0
        ? Offset(offset.dx, offset.dy + rubyBand)
        : offset;
    // 解析当前行实际文字颜色：行级覆盖色优先（当前行 / 上方已播行），
    // 否则回退主题默认色。覆盖时机由调用方决定，见 [_activeColorValue]。
    final int textColorValue = _activeColorValue ?? LyricLayout.textColorValue;
    final int textRed = (textColorValue >> 16) & 0xFF;
    final int textGreen = (textColorValue >> 8) & 0xFF;
    final int textBlue = textColorValue & 0xFF;
    // v4 优化：alpha 变化 < 0.001 且 maxWidth 未变且颜色未变时跳过 set text + layout
    // 新增：line 引用变化时强制 set text + layout，避免 useDuetLayout 切换后
    // _painter 缓存旧文本（带「男：」前缀）导致 alignment 计算用错误宽度
    final bool colorChanged = textColorValue != _lastTextColorValue;
    final bool lineChanged = !identical(_boundLine, line);
    // 临时调试：行切换时打印换行分析（定位歌词重叠）
    if (lineChanged) {
      _debugLogWrap(line, fontSize, maxWidth, plan);
    }
    // alignment 变化时也强制重建（避免 _painter 缓存旧 textAlign 影响多行对齐）
    final bool alignChanged = _lastAlignment != alignment;
    // 字重变化时也强制重建（字重影响字形宽度/换行）
    final bool fontWeightChanged = LyricLayout.fontWeight != _lastFontWeight;
    // 行间距变化时同样强制重建（行盒高度与字形垂直位置都依赖它）
    final bool lineHeightChanged = LyricLayout.lineHeight != _lastSetLineHeight;
    // 字体柔边开关变化时强制重建（样式带/不带 MaskFilter 是两份不同 Span）
    final bool softEdgeChanged =
        LyricLayout.softEdgeAntiAlias != _lastSoftEdge;
    if (lineChanged ||
        (_currentAlpha - _lastSetAlpha).abs() > 0.001 ||
        maxWidth != _lastSetMaxWidth ||
        colorChanged ||
        alignChanged ||
        fontWeightChanged ||
        lineHeightChanged ||
        softEdgeChanged) {
      _painter.text = TextSpan(
        text: line.text,
        style: LyricLayout.paintStyle(
          // 文字颜色从 LyricLayout 获取，支持主题动态切换；
          // 当前行动态字体颜色时用混色后的 RGB
          color: Color.fromRGBO(textRed, textGreen, textBlue, _currentAlpha),
          fontSize: fontSize,
          height: LyricLayout.lineHeight,
        ),
      );
      // 单行的断点由计划决定：按自然宽度排版，避免 TextPainter 因字距/字形
      // 比计划略宽而自行折出第二行（该行会被行盒与模糊图裁掉，表现为半行）。
      // 多行由 _paintMultiLineAligned 按计划逐行绘制，这里保留约束不影响结果。
      _painter.layout(
        maxWidth: plan.isMultiLine
            ? (maxWidth == double.infinity ? double.infinity : maxWidth)
            : double.infinity,
      );
      _lastSetAlpha = _currentAlpha;
      _lastSetMaxWidth = maxWidth;
      _lastTextColorValue = textColorValue;
      _boundLine = line;
      _lastAlignment = alignment;
      _lastFontWeight = LyricLayout.fontWeight;
      _lastSetLineHeight = LyricLayout.lineHeight;
      _lastSoftEdge = LyricLayout.softEdgeAntiAlias;
    }
    // 用 _alignX 计算文本起始 x，与 WordRenderer 一致。
    // 单行：直接用 _painter.width（layout 后的整体宽度）计算 x。
    // 多行：按视觉行拆分绘制，每行独立对齐。
    // 多行判定只看换行计划——测量侧（LyricLayout.lineHeightForRows）用的是同一份
    // rowCount，所以「预留的行高」与「实际画的行数」不可能不一致。
    final bool isMultiLine = plan.isMultiLine;
    if (!isMultiLine) {
      // 单行：直接用整体对齐 x
      final double x = _alignX(
        alignment,
        mainOffset.dx,
        _painter.width,
        viewportWidth,
      );
      _painter.paint(canvas, Offset(x, mainOffset.dy));
      // 单行重置多行行数（防上次多行残留影响翻译副行高度计算）
      _lastMultiLineRowCount = 0;
    } else {
      // 多行：按计划给出的视觉行拆分绘制，每行独立对齐。
      //
      // **必须传原始行顶 `offset`，不能传 `mainOffset`**：多行分支内部
      // `_paintMultiLineAligned` 用 `rubyBodyTops` 逐行定位，而 `rubyBodyTops`
      // 的定义就是「行盒顶 + 本行注音带」（见 `LyricRubyLayout.rowBodyTops`），
      // 注音带已计入。`mainOffset` 额外又加了整行 `rubyBand`，两者相加会把
      // 注音带算两遍 —— 真机表现为「清晰字比模糊图低一条带高、换行时显示为
      // 消失的字偏下重叠」。单行分支不用 `rubyBodyTops`，故仍走 `mainOffset`
      //（那里它承担「注音带把正文整体下移」的职责）。
      _paintMultiLineAligned(
        canvas,
        rubyBand > 0 ? offset : mainOffset,
        line,
        plan,
        fontSize,
        alignment,
        viewportWidth,
        textColorValue,
        maxWidth: maxWidth,
        // 几何让位只看「本行是否有音译」，不看进度门控——避免 progress 刚过
        // 0.001 时续行被瞬间推开（行内行距跳变）；让位量由 pronProgress 平滑缩放。
        hasPronBand: LyricRubyLayout.lineHasPronunciation(line),
        pronProgress: pronProgress,
      );
    }

    // P2-1：注音带（画在正文之上，与正文同一 canvas 变换下）
    if (rubyBand > 0) {
      _paintRubyBand(
        canvas,
        line: line,
        plan: plan,
        offset: offset,
        fontSize: fontSize,
        alignment: alignment,
        viewportWidth: viewportWidth,
        colorValue: textColorValue,
        alpha: _currentAlpha,
      );
    }

    // P2-2：逐字音译带（正文下方）。退场行 pronProgress 衰减 → 带随反向
    // 动画淡出（切行后不再直接消失；点击隐藏 = 切行的反向动画同口径）。
    // alpha 用档位亮度 × pronClearFade × pronProgress：退场行由 painter 注入
    // pronClearFade=1，使带的淡出由进度独占驱动；若沿用 _currentAlpha，
    // 非当前行在 blurFade→1 时 alpha≈0，带会随主行一起瞬间消失、看不到收起。
    if (hasPronBand) {
      _paintPronunciationBand(
        canvas,
        line: line,
        plan: plan,
        offset: offset,
        rubyBand: rubyBand,
        fontSize: fontSize,
        maxWidth: maxWidth,
        alignment: alignment,
        viewportWidth: viewportWidth,
        colorValue: textColorValue,
        alpha: _auxBaseAlpha * pronClearFade * pronProgress,
        pronProgress: pronProgress,
      );
    }

    // 辅助副行（翻译或罗马音）：有内容 + 渐显进度 > 0 时绘制。
    // 根据 displayMode 选择显示 translation 还是 roma。
    // expand / fade 都是**该行自己的**逐行进度（由 AppleLyricsView 按绘制行号
    // 注入）：「所有行」下每行都有各自的副行，切范围 / 切行时逐行平滑过渡；
    // 方向（入场 / 出场）由该行目标是否低于当前进度决定。
    // **不读 showTranslation 做立即短路**：关闭翻译时注入进度衰减到 0、
    // alpha 平滑渐隐至消失——若在此短路，关闭瞬间副行直接消失无动画。
    // 副行字号为主行 70%，alpha = 该行**档位 alpha** × translationOpacity × 进度。
    // 档位 alpha（[_auxBaseAlpha]）是 played / unplayed 透明度与「上方行已播色」
    // 决定的满亮值，于是拖「已播 / 未播歌词透明度」滑块时副行同步变化
    // （旧实现固定 `translationOpacity × 进度`，主行变了副行不动）。
    // 刻意**不用 [_currentAlpha]**：它含 `(1 - blurFade)`，而副行模糊图是异步
    // 烘焙的，就绪前清晰层要单独撑住副行；乘上去会让副行跟着主行一起被压到 0，
    // 表现为切行时「整行闪空」。档位 alpha 不含模糊淡出，正好只跟随用户偏好。
    final auxText =
        LyricPreferences.instance.displayMode == LyricDisplayMode.roma
        ? line.roma
        : line.translation;
    final double transAlpha = LyricLayout.auxAlphaFor(
          isPlayed: _isActive || _lastIsAboveCurrent,
          mainAlpha: _auxBaseAlpha,
          distanceScale: _distanceOpacityScale,
        ) *
        translationFade;
    if (transAlpha > 0.001 && auxText != null && auxText.isNotEmpty) {
      final transFontSize = LyricLayout.translationFontSize(fontSize);
      // 翻转角提前求值：图像路径必须在「是否重排」之前定下来。
      // 含透视矩阵的文字绘制会被 Skia 退化成字形路径逐帧渲染（切行掉帧的
      // 来源），因此翻转期间改用预栅格化图；**过渡中段（角度已归零但进度未就位）**
      // 同样用图，避免副行收起/出现的每一帧都重排文字。图为空时退回文字路径。
      // reveal 模式（淡入）不做翻转，角度恒 0；过渡期仍走预栅格图，
      // 只做无变换绘制 + srcIn 着色，同样避免逐帧重排。
      final double flipAngle = translationReveal
          ? 0.0
          : LyricLayout.sublineFlipAngle(
              translationExpand,
              exiting: translationExiting,
            );
      final AuxTextImage? flipImage =
          (auxImage != null &&
              (flipAngle != 0 || translationExpand < 0.999))
          ? auxImage
          : null;
      // 主文本实际高度（含换行）：与 measureLineHeight 的压缩模型一致。
      // TextPainter 整行高度是完整行高（每行 ≈ mainLineHeight），而
      // _lineHeights 对换行行按 0.8x 压缩，两者不一致会使翻译副行向下偏移
      // 与下一行歌词重叠——多行时用压缩高度反推。
      // 非当前行无音译带静态预留（额外高度随展开进度动画叠加）；退场行按
      // 进度让位——翻译副行必须落在淡出中的音译带下方，否则收起瞬间压住
      // 音译。带主体已住进正文行盒的空白里，只有**伸出量**会越过行盒底，
      // 故这里只让出末视觉行的伸出量（默认行距下 ≈ 0）。
      final double pronAdvanceBelow = hasPronBand
          ? LyricRubyLayout.pronunciationProtrusion(
              mainFontSize: fontSize,
              rowHeight: fontSize *
                  LyricLayout.lineHeight *
                  (plan.rowCount > 1
                      ? LyricLayout.wrapLineHeightFactor
                      : 1.0),
              bandRows: LyricRubyLayout.wrapPronunciationWords(
                rowWords: rubyWordsForRow(
                  words: line.words,
                  rowStarts: plan.rowStarts,
                  rowIndex: plan.rowCount - 1,
                ),
                mainFontSize: fontSize,
                availableWidth: maxWidth,
              ).length,
            ) *
            pronProgress
          : 0;
      final double mainHeight = LyricLayout.lineHeightForRows(
        fontSize * LyricLayout.lineHeight,
        _lastMultiLineRowCount > 0 ? _lastMultiLineRowCount : plan.rowCount,
      ) +
          rubyBand +
          pronAdvanceBelow;
      // 副行"长出/收回"偏移：expand=0 时贴主行底（隐藏位），=1 时到正常位。
      // 先布局副行文本，再按**实际视觉行数**取副行高度：副行过长换行时高度随行数
      // 增长，与 AppleLyricsView 的逐行副行预留（LyricLayout.auxSubHeight）严格同式，
      // 否则预留槽位与副行终点错位（多出来的行压到下一行歌词上）。
      // 副行按计划硬断点（\n），行数直接取计划 rowCount：
      // 与 AppleLyricsView._auxWrapPlans 预留的槽位同式，不会错位重叠。
      final LyricWrapPlan resolvedAuxPlan =
          auxPlan ??
          LyricWrapPlanner.forText(
            auxText,
            LyricLayout.auxStyle(fontSize),
            maxWidth,
            balanced: balanced,
            // 与 LyricLayout.measureAuxRows 同源（否则预留槽位与绘制行数不一致）
            autoSpace: LyricPreferences.instance.autoSpace,
          );
      final bool auxRelayout =
          _auxLayoutStale ||
          !identical(resolvedAuxPlan, _lastAuxPlan) ||
          (transAlpha - _lastAuxTextAlpha).abs() > 0.001 ||
          transFontSize != _lastAuxFontSize ||
          maxWidth != _lastAuxMaxWidth ||
          LyricLayout.translationLineHeight != _lastAuxLineHeight ||
          LyricLayout.fontWeight != _lastAuxWeight ||
          LyricLayout.fontFamily != _lastAuxFamily ||
          textColorValue != _lastAuxColorValue ||
          alignment != _lastAuxAlignment ||
          LyricLayout.softEdgeAntiAlias != _lastAuxSoftEdge;
      // 图像路径不消费段落（宽度/高度/对齐全取自图像），无需逐帧重排。
      if (flipImage == null && auxRelayout) {
        _translationPainter.text = TextSpan(
          text: resolvedAuxPlan.rowTexts.join('\n'),
          style: LyricLayout.paintStyle(
            color: Color.fromRGBO(textRed, textGreen, textBlue, transAlpha),
            fontSize: transFontSize,
            height: LyricLayout.translationLineHeight,
          ),
        );
        // textAlign 必须在 layout 前写入：setter 会 markNeedsLayout，
        // 在 layout 后改成非 start（居中/置右）会让紧接着的 paint 抛
        // 「几何未计算」并中断整层后续行绘制（副行「所有行」+ 歌词居中时
        // 上下文行消失/错乱的根因）。
        _translationPainter.textAlign = _duetToTextAlign(alignment);
        _translationPainter.layout(
          maxWidth: maxWidth == double.infinity ? double.infinity : maxWidth,
        );
        _auxLayoutStale = false;
        _lastAuxPlan = resolvedAuxPlan;
        _lastAuxTextAlpha = transAlpha;
        _lastAuxFontSize = transFontSize;
        _lastAuxMaxWidth = maxWidth;
        _lastAuxLineHeight = LyricLayout.translationLineHeight;
        _lastAuxWeight = LyricLayout.fontWeight;
        _lastAuxFamily = LyricLayout.fontFamily;
        _lastAuxColorValue = textColorValue;
        _lastAuxAlignment = alignment;
        _lastAuxSoftEdge = LyricLayout.softEdgeAntiAlias;
      } else if (flipImage != null) {
        _auxLayoutStale = true;
      }
      final double subH = LyricLayout.auxSubHeight(
        fontSize,
        resolvedAuxPlan.rowCount,
      );
      final double transY =
          offset.dy +
          mainHeight +
          transFontSize * 0.3 +
          subH * (translationExpand - 1.0);
      // 翻译副行对齐跟随原文，用 _alignX 计算起始 x（图像路径取图像逻辑宽度，
      // 与文字路径的 TextPainter.width 同口径，落点一致）。
      final double sublineWidth = flipImage?.width ?? _translationPainter.width;
      final double sublineHeight =
          flipImage?.height ?? _translationPainter.height;
      final double transX = _alignX(
        alignment,
        offset.dx,
        sublineWidth,
        viewportWidth,
      );
      _paintTranslation(
        canvas,
        Offset(transX, transY),
        angle: flipAngle,
        sublineWidth: sublineWidth,
        sublineHeight: sublineHeight,
        colorValue: textColorValue,
        alpha: transAlpha,
        image: flipImage,
      );
    }
  }

  /// 绘制翻译副行（含日历式翻转或淡入渐显展开）。
  ///
  /// [at] 为副行文本的绘制原点（左上角）。翻转模式绕 [LyricLayout.sublineFlipAnchorY]
  /// 给出的锚线进行：入场绕底边从下翻出、出场绕顶边向上翻走。角度恰为 0
  /// （已就位 / reveal 模式）时不施加任何画布变换，走与改造前完全一致的直绘
  /// 路径——稳态每帧只做一次浮点比较，无额外 save/transform/restore 开销。
  ///
  /// [image] 非空时用预栅格化图代替文字做透视绘制：透视变换作用在纹理四边形上，
  /// 避免文字走透视矩阵触发字形路径渲染。图内文字烘焙为白色，主题色与 alpha
  /// 在此用 `srcIn` 着色。reveal 模式下 [angle] 为 0，同一分支只做无变换着色。
  void _paintTranslation(
    Canvas canvas,
    Offset at, {
    required double angle,
    required double sublineWidth,
    required double sublineHeight,
    required int colorValue,
    required double alpha,
    AuxTextImage? image,
  }) {
    if (image == null && angle == 0) {
      _translationPainter.paint(canvas, at);
      return;
    }
    final bool transformed = angle != 0;
    if (transformed) {
      // 锚点同时给出 x（= 副行水平中点，透视投影中心）与 y（旋转锚线）：
      // 只平移 y 会让透视除法绕画布左上角进行，翻转时副行整体左漂。
      final Offset anchor = LyricLayout.sublineFlipAnchor(
        transX: at.dx,
        sublineWidth: sublineWidth,
        transY: at.dy,
        sublineHeight: sublineHeight,
        exiting: translationExiting,
      );
      canvas.save();
      canvas.transform(
        LyricLayout.sublineFlipMatrix(angle: angle, anchor: anchor).storage,
      );
    }
    if (image != null) {
      debugFlipImageDraws++;
      // 白字烘焙图 + srcIn：一次着色同时给出主题色与淡出 alpha。
      _auxImagePaint.colorFilter = ColorFilter.mode(
        Color.fromRGBO(
          (colorValue >> 16) & 0xFF,
          (colorValue >> 8) & 0xFF,
          colorValue & 0xFF,
          alpha.clamp(0.0, 1.0),
        ),
        BlendMode.srcIn,
      );
      canvas.drawImageRect(
        image.image,
        Rect.fromLTWH(
          0,
          0,
          image.image.width.toDouble(),
          image.image.height.toDouble(),
        ),
        // 柔边图四周含 pad：向左上偏移并放大 2*pad，文字落点与对齐不变。
        Rect.fromLTWH(
          at.dx - image.pad,
          at.dy - image.pad,
          image.width + image.pad * 2,
          image.height + image.pad * 2,
        ),
        _auxImagePaint,
      );
    } else {
      _translationPainter.paint(canvas, at);
    }
    if (transformed) canvas.restore();
  }

  /// 临时调试：打印行换行分析（换行计划 vs TextPainter 行数），定位歌词重叠。
  void _debugLogWrap(
    LyricLine line,
    double fontSize,
    double maxWidth,
    LyricWrapPlan plan,
  ) {
    // 诊断日志仅在 debug 构建产出：layout + computeLineMetrics 有实打实的开销，
    // release 包不应为一条被丢弃的 print 付这笔账。
    if (!kDebugMode) return;
    final StringBuffer sb = StringBuffer();
    sb.write(
      '[LyricWrap] LR hasWord=${line.hasWordTiming} '
      'text="${line.text}" maxW=${maxWidth.toStringAsFixed(1)} fs=$fontSize',
    );
    if (line.hasWordTiming) {
      sb.write(' planRows=${plan.rowCount} starts=${plan.rowStarts}');
      sb.write(' rows=${plan.rowTexts.map((t) => '"$t"').join(' ')}');
    } else {
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: line.text,
          style: TextStyle(
            fontSize: fontSize,
            height: LyricLayout.lineHeight,
            fontFamily: LyricLayout.fontFamily,
            fontWeight: LyricLayout.fontWeight,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: maxWidth);
      sb.write(' tpRows=${tp.computeLineMetrics().length}');
      tp.dispose();
    }
    // ignore: avoid_print
    if (kDebugMode) print(sb.toString());
  }

  /// 多行文本按行独立对齐绘制：按视觉行拆分文本，每行用对应 x 偏移。
  ///
  /// [hasPronBand] / [pronProgress] / [maxWidth]：退场行的音译带仍在收起时，
  /// 续行正文必须像当前行（WordRenderer）一样为音译带让位，且让位量随
  /// [pronProgress] 同步塌缩——否则切行瞬间行距跳变、带压住续行正文
  /// （真机「换行的行内行距异常」）。稳态（pronProgress=0）让位量归零。
  void _paintMultiLineAligned(
    Canvas canvas,
    Offset offset,
    LyricLine line,
    LyricWrapPlan plan,
    double fontSize,
    DuetAlignment alignment,
    double viewportWidth,
    int textColorValue, {
    required double maxWidth,
    required bool hasPronBand,
    required double pronProgress,
  }) {
    final int textRed = (textColorValue >> 16) & 0xFF;
    final int textGreen = (textColorValue >> 8) & 0xFF;
    final int textBlue = textColorValue & 0xFF;
    // 视觉行文本直接来自换行计划：
    // - KRC 行：words 空间，每行是若干 word 文本的重拼（与 WordRenderer 同源）
    // - 纯文本/LRC 行：segments 空间（开启平衡）或 painterWrap（关闭平衡）
    final List<String> rowTexts = plan.rowTexts;
    // 每行独立绘制。
    // 换行行盒模型（与 LyricLayout.measureLineHeight 一致）：
    //   - 第 1 个视觉行（主行）：完整行高 mainLineHeight，从 offset.dy 开始；
    //   - 换行行：0.8x 行高（height = lineHeight × wrapLineHeightFactor），
    //     从主行底部（offset.dy + mainLineHeight）开始，后续每行再 +0.8x 行高。
    // 旧实现把每行都画在 i * wrapLineHeight 且用完整行高：行盒（≈mainLineHeight）
    // 大于 0.8x 间距导致相邻行盒重叠，且主行被压在 0.8x 位置与换行行错位。
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    final double wrapLineHeight =
        mainLineHeight * LyricLayout.wrapLineHeightFactor;
    _lastMultiLineRowCount = rowTexts.length;
    final int rgb = (textRed << 16) | (textGreen << 8) | textBlue;
    final FontWeight weight = LyricLayout.fontWeight;
    final String? family = LyricLayout.fontFamily;
    final bool softEdge = LyricLayout.softEdgeAntiAlias;
    // P2-1：逐视觉行注音带（无注音时全 0，下方全部退化为原行为）
    final List<double> rubyBands = LyricRubyLayout.bandsPerRow(
      words: line.words,
      rowStarts: plan.rowStarts,
      rowCount: plan.rowCount,
      mainFontSize: fontSize,
    );
    final bool hasRuby = rubyBands.any((double b) => b > 0);
    // 续行正文的让位几何必须与本行音译带绘制（_paintPronunciationBand）
    // 同源：只让出「带块超出本行行盒尾随留白」的溢出量，并随进度塌缩——
    // 带装进留白时（默认行距）让位为 0，切行不再有行距跳变（真机
    // 「开启逐字罗马音后行距偏大」）。
    final List<double> pronAdvances = hasPronBand
        ? LyricRubyLayout.wrappedPronunciationAdvancesPerRow(
            words: line.words,
            rowStarts: plan.rowStarts,
            rowCount: plan.rowCount,
            mainFontSize: fontSize,
            mainLineHeight: mainLineHeight,
            availableWidth: maxWidth,
          )
        : const <double>[];
    final bool needBodyTops = hasRuby || hasPronBand;
    final List<double> rubyBodyTops = needBodyTops
        ? LyricRubyLayout.rowBodyTops(
            mainLineHeight: mainLineHeight,
            wrapLineHeight: wrapLineHeight,
            bands: rubyBands,
            pronBands: pronAdvances.isEmpty
                ? const <double>[]
                : pronAdvances
                    .map((double a) => a * pronProgress)
                    .toList(),
          )
        : const <double>[];
    // 槽位数按本行视觉行数补齐（历史最长行决定上限，个位数，无需淘汰）。
    while (_rowSlots.length < rowTexts.length) {
      _rowSlots.add(_RowSlot());
    }
    for (int i = 0; i < rowTexts.length; i++) {
      final bool isFirstRow = i == 0;
      // 第 1 行完整行高；换行行 0.8x 行高（行盒=行距，避免行盒重叠）
      final double rowHeight = isFirstRow
          ? LyricLayout.lineHeight
          : LyricLayout.lineHeight * LyricLayout.wrapLineHeightFactor;
      final _RowSlot slot = _rowSlots[i];
      // 守卫字段逐项比对：文本 / 字号 / 行盒 / 字重 / 字族 / 颜色 / alpha。
      // alpha 用标量阈值比较（与单行分支同阈值 0.001），不做字典键 —— 避免淡入
      // 淡出期 key 爆炸导致内存/GC 反涨；稳态下 _currentAlpha 收敛为常量 → 命中。
      final bool needLayout =
          slot.text != rowTexts[i] ||
          slot.fontSize != fontSize ||
          slot.rowHeight != rowHeight ||
          slot.weight != weight ||
          slot.family != family ||
          slot.rgb != rgb ||
          slot.softEdge != softEdge ||
          (slot.alpha - _currentAlpha).abs() > 0.001;
      if (needLayout) {
        slot.painter.text = TextSpan(
          text: rowTexts[i],
          style: LyricLayout.paintStyle(
            color: Color.fromRGBO(textRed, textGreen, textBlue, _currentAlpha),
            fontSize: fontSize,
            height: rowHeight,
          ),
        );
        slot.painter.layout(maxWidth: double.infinity);
        debugRowLayoutCount++;
        slot
          ..text = rowTexts[i]
          ..fontSize = fontSize
          ..rowHeight = rowHeight
          ..weight = weight
          ..family = family
          ..rgb = rgb
          ..softEdge = softEdge
          ..alpha = _currentAlpha;
      }
      // 对齐继续用被绘制 painter 自身的 .width（不换用 plan.rowWidths：真实
      // 字体 kerning 下后者可能与实际排版宽不等，破坏既有 0.5px 断言/右缘）。
      final double x = _alignX(
        alignment,
        offset.dx,
        slot.painter.width,
        viewportWidth,
      );
      final double y = isFirstRow
          ? offset.dy
          : offset.dy + mainLineHeight + (i - 1) * wrapLineHeight;
      // P2-1：有注音时该视觉行正文下移本行注音带高度
      final double yWithRuby =
          i < rubyBodyTops.length ? offset.dy + rubyBodyTops[i] : y;
      slot.painter.paint(canvas, Offset(x, yWithRuby));
    }
  }

  /// 注音绘制器（跨帧复用；reset / dispose 时 clear）。
  final RubyBandPainter _rubyBandPainter = RubyBandPainter();

  /// P2-2：音译绘制器（跨帧复用）。
  final RubyBandPainter _pronunciationPainter = RubyBandPainter();

  /// 绘制整行的逐字音译带（正文下方；无逐字音译的行不会调用）。
  ///
  /// 退场行是**反向动画**内容：pronProgress 从 1 衰减到 0，带随 alpha 与
  /// 位置同缩放淡出（与行高动画叠加同口径）。罗马音常比原文长——按可用
  /// 宽度词级贪心断成多条带行，每条独立对齐（恒落在左右边距内），
  /// 堆叠向下生长（与行高预留同源）。
  void _paintPronunciationBand(
    Canvas canvas, {
    required LyricLine line,
    required LyricWrapPlan plan,
    required Offset offset,
    required double rubyBand,
    required double fontSize,
    required double maxWidth,
    required DuetAlignment alignment,
    required double viewportWidth,
    required int colorValue,
    required double alpha,
    required double pronProgress,
  }) {
    if (plan.rowStarts.isEmpty) return;
    final int textRed = (colorValue >> 16) & 0xFF;
    final int textGreen = (colorValue >> 8) & 0xFF;
    final int textBlue = colorValue & 0xFF;
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    final double wrapLineHeight =
        mainLineHeight * LyricLayout.wrapLineHeightFactor;
    final List<double> rubyBands = LyricRubyLayout.bandsPerRow(
      words: line.words,
      rowStarts: plan.rowStarts,
      rowCount: plan.rowCount,
      mainFontSize: fontSize,
    );
    // 音译带只让出**额外预留量**：带锚在正文基线下方、优先住进行盒自带的
    // 空白并借用下一行行盒顶部的无墨区，默认行距下为 0，续行不再被整条带高
    // 推开（与 WordRenderer 同口径）。
    final List<double> pronAdvances =
        LyricRubyLayout.wrappedPronunciationAdvancesPerRow(
      words: line.words,
      rowStarts: plan.rowStarts,
      rowCount: plan.rowCount,
      mainFontSize: fontSize,
      mainLineHeight: mainLineHeight,
      availableWidth: maxWidth,
    );
    final List<double> bodyTops = LyricRubyLayout.rowBodyTops(
      mainLineHeight: mainLineHeight,
      wrapLineHeight: wrapLineHeight,
      bands: rubyBands,
      pronBands: pronAdvances,
    );
    final int wordCount = line.words.length;
    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeight(fontSize, hasPronunciation: true);
    for (int r = 0; r < plan.rowCount; r++) {
      final int start = plan.rowStarts[r];
      final int end = r + 1 < plan.rowStarts.length
          ? plan.rowStarts[r + 1]
          : wordCount;
      if (start < 0 || start >= wordCount || end <= start) continue;
      final List<LyricWord> rowWords = line.words.sublist(
        start,
        end > wordCount ? wordCount : end,
      );
      final List<List<LyricWord>> bandLines = LyricRubyLayout.wrapPronunciationWords(
        rowWords: rowWords,
        mainFontSize: fontSize,
        availableWidth: maxWidth,
      );
      // 带装进留白时 advance 为 0——不能据此跳行，否则带整条不画；
      // 该视觉行有没有读音由 bandLines 自己回答。
      if (bandLines.isEmpty) continue;
      for (int k = 0; k < bandLines.length; k++) {
        final List<LyricWord> seg = bandLines[k];
        final List<double> segWidths = seg
            .map((LyricWord w) => RubyWidthCache.of(
                  w.pronunciation,
                  LyricRubyLayout.pronunciationStyle(fontSize),
                ))
            .toList();
        final double segWidth = segWidths.fold<double>(0, (s, w) => s + w);
        final double baseX = _alignX(
          alignment,
          offset.dx,
          segWidth,
          viewportWidth,
        );
        final double bodyTop =
            offset.dy + rubyBand + (r < bodyTops.length ? bodyTops[r] : 0);
        final double rowLineHeight = r == 0 ? mainLineHeight : wrapLineHeight;
        // 带顶基准 = 正文基线 + 降部余量（见 LyricRubyLayout.pronunciationTopOffset）：
        // 带紧贴正文下缘、落在行盒自带的空白里，不再吊在行盒底之外。
        final double bandAnchorY =
            bodyTop + LyricRubyLayout.pronunciationTopOffset(fontSize, rowLineHeight);
        // 音译是稳态内容：进度恒 1，用已播色绘制；带块随 pronProgress 淡出
        _pronunciationPainter.paintPronunciation(
          canvas,
          rowWords: seg,
          wordWidths: segWidths,
          wordProgress: List<double>.filled(seg.length, 1.0),
          baseX: baseX,
          bandTop: bandAnchorY + (k * bandHeight) * pronProgress,
          mainFontSize: fontSize,
          playedColor: Color.fromRGBO(textRed, textGreen, textBlue, alpha),
          unplayedColor: Color.fromRGBO(textRed, textGreen, textBlue, alpha),
          bandHeight: bandHeight,
        );
      }
    }
  }

  /// 绘制整行的注音带（无注音的行不会调用本方法）。
  ///
  /// 与 [WordRenderer._paintRubyBandRow] 同源：落点由 [rubyRunsForRowMeasured]
  /// 按正文逐字 advance 累加算出，故注音对准自己的字。
  void _paintRubyBand(
    Canvas canvas, {
    required LyricLine line,
    required LyricWrapPlan plan,
    required Offset offset,
    required double fontSize,
    required DuetAlignment alignment,
    required double viewportWidth,
    required int colorValue,
    required double alpha,
  }) {
    if (plan.rowStarts.isEmpty) return;
    final int textRed = (colorValue >> 16) & 0xFF;
    final int textGreen = (colorValue >> 8) & 0xFF;
    final int textBlue = colorValue & 0xFF;
    final double band = LyricRubyLayout.bandHeightForLine(line, fontSize);
    if (band <= 0) return;
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    final double wrapLineHeight =
        mainLineHeight * LyricLayout.wrapLineHeightFactor;
    final List<double> bands = LyricRubyLayout.bandsPerRow(
      words: line.words,
      rowStarts: plan.rowStarts,
      rowCount: plan.rowCount,
      mainFontSize: fontSize,
    );
    final List<double> bodyTops = LyricRubyLayout.rowBodyTops(
      mainLineHeight: mainLineHeight,
      wrapLineHeight: wrapLineHeight,
      bands: bands,
    );
    for (int r = 0; r < plan.rowCount; r++) {
      final List<LyricWord> rowWords = rubyWordsForRow(
        words: line.words,
        rowStarts: plan.rowStarts,
        rowIndex: r,
      );
      if (rowWords.isEmpty) continue;
      bool anyRuby = false;
      for (final LyricWord w in rowWords) {
        if (w.hasRuby) {
          anyRuby = true;
          break;
        }
      }
      if (!anyRuby) continue;
      // 该视觉行正文的宽度（对齐用）：与 _paintMultiLineAligned 同一来源
      final String rowText = r < plan.rowTexts.length ? plan.rowTexts[r] : '';
      final double rowWidth = RubyWidthCache.of(
        rowText,
        LyricLayout.mainStyle(fontSize),
      );
      final double baseX = _alignX(
        alignment,
        offset.dx,
        rowWidth,
        viewportWidth,
      );
      final double bodyTop = offset.dy + (r < bodyTops.length ? bodyTops[r] : 0);
      // 正文逐字落点与 LineRenderer 的多行绘制同源：按 _RowSlot 的实际排版
      // 宽度取该行字宽（这里用 advance 累加，与 note 的居中口径一致）。
      final List<double> lefts = <double>[];
      final List<double> widths = <double>[];
      final TextStyle mainStyle = LyricLayout.mainStyle(fontSize);
      double cursorX = 0;
      for (final LyricWord w in rowWords) {
        final double cw = RubyWidthCache.of(w.text, mainStyle);
        lefts.add(cursorX);
        widths.add(cw);
        cursorX += cw;
      }
      _rubyBandPainter.paint(
        canvas,
        rowWords: rowWords,
        wordLefts: lefts,
        wordWidths: widths,
        baseX: baseX,
        rowBodyTop: bodyTop,
        mainFontSize: fontSize,
        // 该视觉行的实际行盒高（主行全高、换行行 0.8x），与正文绘制同源
        mainLineHeight: r == 0 ? mainLineHeight : wrapLineHeight,
        color: Color.fromRGBO(textRed, textGreen, textBlue, alpha.clamp(0.0, 1.0)),
      );
    }
  }

  /// 根据对唱对齐方式计算文本起始 x 坐标（与 [WordRenderer._alignX] 一致）。
  /// [leftPadding] 为左侧 1em 边距（即 offset.dx），右侧对称留白。
  double _alignX(    DuetAlignment alignment,
    double leftPadding,
    double textWidth,
    double viewportWidth,
  ) {
    if (viewportWidth <= 0 ||
        alignment == DuetAlignment.defaultAlign ||
        alignment == DuetAlignment.left) {
      return leftPadding;
    }
    if (alignment == DuetAlignment.right) {
      return viewportWidth - leftPadding - textWidth;
    }
    // center
    return (viewportWidth - textWidth) / 2;
  }

  /// 对唱对齐方式 → TextAlign 映射（用于多行翻译副行内部对齐）。
  /// left/defaultAlign → start（左对齐）
  /// right → end（右对齐）
  /// center → center（居中）
  static TextAlign _duetToTextAlign(DuetAlignment alignment) {
    switch (alignment) {
      case DuetAlignment.center:
        return TextAlign.center;
      case DuetAlignment.right:
        return TextAlign.end;
      default:
        return TextAlign.start;
    }
  }

  /// 重置状态：alpha 回到暗态渐隐基线（默认 0.2），isActive=false。
  ///
  /// **v4 优化**：重置 alpha 缓存字段，下次 paintLine 会重新 set text + layout。
  void reset() {
    _isActive = false;
    _currentAlpha = LyricLayout.darkAlphaFor(0.0);
    _targetAlpha = LyricLayout.darkAlphaFor(0.0);
    _isConverged = true;
    _isExitFading = false;
    _exitRate = _exitFadeSpeed;
    _lastSetAlpha = -1;
    _lastSetMaxWidth = -1;
    _lastTextColorValue = -1;
    _lastFontWeight = FontWeight.normal;
    _lastSoftEdge = false;
    _lastSetLineHeight = -1;
    _boundLine = null;
    _activeColorValue = null;
    _lastAlignment = DuetAlignment.defaultAlign;
    // 同步重置 setLineState 输入缓存，避免 reset 后下次 setLineState 误命中早退
    _lastIsActive = false;
    _lastScale = double.nan;
    _lastBlurFade = double.nan;
    _lastBlurActive = false;
    _lastActiveColorValue = null;
    _lastPlayedOpacity = -1;
    _lastUnplayedOpacity = -1;
    _lastIsAboveCurrent = false;
    _lastDistanceOpacityScale = 1.0;
    _distanceOpacityScale = 1.0;
    // 折行槽位失效：清文本令下次绘制必重排（painter 实例保留复用）
    for (final slot in _rowSlots) {
      slot.text = null;
    }
    // 副行布局缓存失效（计划引用置空 → 下次必重排）
    _lastAuxPlan = null;
    _lastAuxSoftEdge = false;
    // P2-1 / P2-2：注音与音译绘制器缓存一并释放
    _rubyBandPainter.clear();
    _pronunciationPainter.clear();
  }

  /// 最终释放渲染器持有的测量与绘制器。
  void dispose() {
    reset();
    _staticImage?.dispose();
    _staticImage = null;
    _painter.dispose();
    _translationPainter.dispose();
    for (final slot in _rowSlots) {
      slot.painter.dispose();
    }
    _rowSlots.clear();
  }
}

/// 折行单视觉行的排版缓存槽位（复用 TextPainter 跨帧绘制同一行盒/样式的文本）。
class _RowSlot {
  final TextPainter painter = TextPainter(textDirection: TextDirection.ltr);
  String? text;
  double fontSize = -1;
  double rowHeight = -1;
  // alpha 哨兵取 -1（合法 alpha ∈ [0,1]），保证首次写入必定重排
  double alpha = -1;
  FontWeight weight = FontWeight.normal;
  String? family;
  int rgb = -1;
  bool softEdge = false;
}
