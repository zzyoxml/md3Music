/// 翻译副行（AM 歌词）的出入场动画模式。
///
/// - [LyricAuxAnim.flip]：原有日历式 3D 翻转（默认，升级用户观感不变）。
/// - [LyricAuxAnim.reveal]：与逐字罗马音带同节奏的渐显 / 槽位展开，
///   不做 3D 透视翻转。
enum LyricAuxAnim {
  flip,
  reveal,
}

/// 解析持久化字符串；未知 / null 一律回退 [LyricAuxAnim.flip]。
LyricAuxAnim auxAnimFromName(String? name) {
  switch (name) {
    case 'reveal':
      return LyricAuxAnim.reveal;
    default:
      return LyricAuxAnim.flip;
  }
}

/// 设置页下拉条目名。
String auxAnimLabel(LyricAuxAnim anim) {
  switch (anim) {
    case LyricAuxAnim.flip:
      return '日历翻转';
    case LyricAuxAnim.reveal:
      return '逐字罗马同款';
  }
}

/// 逐字罗马音带（也是 reveal 模式翻译副行）的入场时长（ms）。
///
/// 与 `AppleLyricsView._pronTransDurMs` 的唯一公式同源：紧凑利落，
/// 为副行基准时长的 50%，夹在 [40, 500]ms。
double auxRevealEnterDurationMs(double baseMs) =>
    (baseMs * 0.5).clamp(40.0, 500.0).toDouble();

/// 逐字罗马音带（也是 reveal 模式翻译副行）的出场时长（ms）。
///
/// 与副行切换同全长，夹在 [40, 600]ms；收起余量与展开量共享时间锚，
/// 保持与现有副行高度过渡的连续性。
double auxRevealExitDurationMs(double baseMs) =>
    baseMs.clamp(40.0, 600.0).toDouble();