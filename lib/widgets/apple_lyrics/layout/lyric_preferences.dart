import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/windows_default_font.dart';
import '../../flowing_background_style.dart';
import 'lyric_aux_animation.dart';
import 'lyric_aux_scope.dart';

/// 歌词字体来源枚举（与全局 [FontSource] 解耦，允许歌词使用与 UI 不同的字体）。
///
/// - [LyricFontSource.system]：使用手机系统字体（默认，符合"优先展示用户手机字体"需求）
/// - [LyricFontSource.bundled]：已废弃（内置 SimHei 已移除，仅保留枚举值以稳定
///   `fontSource.index` 的原生契约 0=system 1=bundled 2=custom），行为等同 system
/// - [LyricFontSource.custom]：使用用户通过 SAF 选择的 TTF/OTF 文件
enum LyricFontSource { system, bundled, custom }

/// 歌词辅助行显示模式：翻译 or 罗马音。
///
/// - [LyricDisplayMode.translation]：显示中文翻译（默认）
/// - [LyricDisplayMode.roma]：显示罗马音/音译
///
/// 仅当 [LyricPreferences.showTranslation] 为 true 时副行才显示，
/// [displayMode] 决定显示哪个字段。
enum LyricDisplayMode { translation, roma }

/// 字内渐变（当前行扫光）模型：classic = 本仓原有宽过渡带；sweep = 移植自 myune 的扫光。
///
/// - [LyricFillMode.classic]：原有「行内累计宽度 maskX + 固定过渡半宽（行内平均字宽）」
///   模型，过渡带宽、边缘柔和。
/// - [LyricFillMode.sweep]：myune 扫光模型——前端沿**墨迹长度**推进（字间空白瞬时跨越），
///   羽化宽度按字宽 + 时长自适应（快字宽、慢字窄），过渡带更锐利（默认）。
///
/// 与 [LyricFontSource] / [LyricDisplayMode] 一样，持久化时存 `name`，未知值回退默认。
enum LyricFillMode { classic, sweep }

/// 歌词动态颜色的「赋色方式」（二选一，仅 AM 播放器 + 开启「歌词动态颜色」时生效）。
///
/// - [LyricFillStyle.lineUniform]：整行赋色（默认，历史行为）——当前行统一使用
///   「白 × 混色比例 + 封面提取色」混色，字内渐变只改透明度。
/// - [LyricFillStyle.wordGradient]：渐变赋色——当前行字内渐变的**未播端**
///   用未经混色的封面取色、**已播端**过渡到纯白，唱到之处封面色"过曝"
///   成白色，产生光学感。
/// - [LyricFillStyle.backgroundBloom]：背景增透——条带取色源改为**当前行背后
///   的实拍背景色**（模糊封面 / 流光背景 + 蒙版层），经提亮加饱和后供过曝
///   曲线使用，光学观感为"背后背景色过曝偏向白色"；需向视图注入采样 key
///   （见 AppleLyricsView.backgroundSamplerKey），未注入时退回封面提取色。
///
/// 与 [LyricFillMode] 一样，持久化时存 `name`，未知值回退默认。
enum LyricFillStyle { lineUniform, wordGradient, backgroundBloom }

/// 辉光触发判定模式：自适应 or 固定时长。
///
/// - [GlowThresholdMode.adaptive]：原有判定——按歌曲 BPM / KRC 歌词字长中位数
///   × 阈值系数（[LyricPreferences.glowThresholdFactor]）自适应推断触发阈值。
/// - [GlowThresholdMode.fixed]：固定时长判定——字时长 >= 固定阈值
///   （[LyricPreferences.glowFixedThresholdMs]，默认 1000ms）才触发辉光（默认）。
///
/// 与 [LyricFillMode] 一样，持久化时存 `name`，未知值回退默认。
enum GlowThresholdMode { adaptive, fixed }

/// 歌词整体水平位置（三选一；AM 默认置左，MD3 默认居中，分别保存）。
///
/// 与「男女对唱歌词优化」互斥：对唱开启时逐行性别/歌手对齐接管，本设置
/// 不生效（设置页同时禁用下拉，但保留用户已选的值）；关闭对唱后所有歌词行
/// 统一按此位置排版。
enum LyricPosition { left, center, right }

/// 持久化 name → [LyricPosition]；null / 未知值一律回退 [LyricPosition.left]。
LyricPosition lyricPositionFromName(String? name) => switch (name) {
      'center' => LyricPosition.center,
      'right' => LyricPosition.right,
      _ => LyricPosition.left,
    };

/// 三选一的中文标签（设置页下拉条目）。
String lyricPositionLabel(LyricPosition position) => switch (position) {
      LyricPosition.left => '置左',
      LyricPosition.center => '居中',
      LyricPosition.right => '置右',
    };

/// 赋色方式的中文标签（设置页二选一下拉条目）。
String lyricFillStyleLabel(LyricFillStyle style) => switch (style) {
      LyricFillStyle.lineUniform => '整行赋色',
      LyricFillStyle.wordGradient => '渐变赋色',
      LyricFillStyle.backgroundBloom => '背景增透',
    };

/// 歌词显示偏好设置（字号 + 行间距 + 字体）。
///
/// 提供全局静态访问 + ChangeNotifier 通知，供 AppleLyricsView、
/// 设置页滑块、长按菜单共同读写。
///
/// 偏好通过 SharedPreferences 持久化。
///
/// 字号范围：[minFontSize] ~ [maxFontSize]，默认 [defaultFontSize]。
/// 行间距系数范围：[minLineSpacing] ~ [maxLineSpacing]，默认 [defaultLineSpacing]。
/// 实际行高 = (fontSize / defaultFontSize) * lineSpacing。
///
/// 字体来源（[fontSource]）独立于全局 ThemeProvider，允许歌词使用专属字体。
/// 自定义字体通过 Flutter [FontLoader] 动态注册，family 名固定为
/// [lyricCustomFontFamily]；切换为 system/bundled 时该 family 不会被使用。
class LyricPreferences extends ChangeNotifier {
  LyricPreferences._();
  static final LyricPreferences instance = LyricPreferences._();

  /// 歌词自定义字体注册到 Flutter 的 family 名（固定）
  static const String lyricCustomFontFamily = 'LyricUserCustomFont';

  // ============== 范围与默认值 ==============

  /// 字号最小值（px）；缩放后的最终字号由
  /// [LyricLayout.clampReadableFontSize] 兜可读下限，不靠此值。
  static const double minFontSize = 12;

  /// 字号最大值（px）
  static const double maxFontSize = 50;

  /// 字号默认值（px）
  ///
  /// 这是公式 `(fontSize / defaultFontSize) * lineSpacing` 中的分母，
  /// 保持 15px 不变。改动此值会影响所有用户计算出的实际行高。
  static const double defaultFontSize = 15;

  /// 「整体字号偏移」范围与默认值（P2-8）。
  ///
  /// 该值**不改主行字号**，只按比例缩放**歌词副行**（翻译 / 罗马音）字号，
  /// 即「副行整体大一点但主行不变」。缩放比 = `(fontSize + offset) / fontSize`，
  /// 下限 0.6（低于此副行会跌破可读下限，失去意义）。
  ///
  /// 注意：**间奏点不跟随本偏移**——它是独立元素，尺寸只由主行字号与
  /// 它自己的三个系数（半径 / 间距 / 起始位置）决定。
  static const double minTextSizeOffset = -10;
  static const double maxTextSizeOffset = 20;
  static const double defaultTextSizeOffset = 0;

  /// 整体字号缩放的比率下限（对应 LyricKt 的 `.coerceAtLeast(.5f)`，
  /// 本仓收紧到 0.6 以免副行跌破 12px 可读下限）。
  static const double minTextSizeScale = 0.6;

  /// 用户首选项的字号默认值（px）
  ///
  /// 新用户首次进入时歌词显示的字号。保持 22px 让初始实际行高为
  /// (22/15)*1.5 = 2.20×，更符合阅读习惯。
  static const double defaultUserFontSize = 22;

  /// 行间距系数最小值
  ///
  /// 下限 0.5 允许把行间距压到比默认行高更紧（0.5×），用于紧凑排版偏好。
  static const double minLineSpacing = 0.5;

  /// 行间距系数最大值
  static const double maxLineSpacing = 2.0;

  /// 行间距系数默认值
  static const double defaultLineSpacing = 1.5;

  /// 字重最小值（FontWeight.value，细体）
  static const int minFontWeight = 300;

  /// 字重最大值（FontWeight.value，黑体）
  ///
  /// FontWeight 构造允许 0~1000 的连续数值；歌词上限按 900（黑体）截断，
  /// 再高在部分平台字体会被合成加粗，观感失真。
  static const int maxFontWeight = 900;

  /// 字重默认值（FontWeight.value，常规）
  ///
  /// 与当前未设置字重时的渲染外观（Flutter 默认 FontWeight.normal=400）一致。
  static const int defaultFontWeight = 400;

  /// 辉光触发阈值系数最小值
  ///
  /// 触发阈值 = 歌词字长中位数 × 该系数；系数越小越容易触发辉光。
  static const double minGlowThresholdFactor = 1.0;

  /// 辉光触发阈值系数最大值
  static const double maxGlowThresholdFactor = 2.0;

  /// 辉光触发阈值系数默认值
  static const double defaultGlowThresholdFactor = 1.2;

  /// 辉光固定时长判定阈值下限（ms，安卓/全局基线）。
  static const double minGlowFixedThresholdMs = 500;

  /// 辉光固定时长判定阈值上限（ms，安卓/全局基线）。
  static const double maxGlowFixedThresholdMs = 2000;

  /// 辉光固定时长判定阈值默认值（ms，安卓/全局基线）。
  static const double defaultGlowFixedThresholdMs = 1000;

  /// 非当前行缩放最小值（安卓/全局基线）。
  ///
  /// 0.80 时背景行明显后退，再小会与当前行脱节。
  static const double minInactiveScale = 0.80;

  /// 非当前行缩放最大值。1.0 = 关闭缩放（所有行等大）。
  static const double maxInactiveScale = 1.00;

  /// 非当前行缩放默认值（安卓/全局基线）。
  ///
  /// 0.850：默认让背景行比当前行略小，突出当前行。仅对新安装用户生效，
  /// 已持久化的旧值不会被覆盖。
  static const double defaultInactiveScale = 0.850;

  /// 非当前行缩放滑块档位：0.80~1.00 共 40 档，步长 0.005。
  static const int inactiveScaleDivisions = 40;

  /// 当前行垂直锚位最小值（视口高度比例）。
  ///
  /// 0.15 时当前行贴近顶部，上方几乎不显示已唱过的行。
  static const double minAlignPosition = 0.15;

  /// 当前行垂直锚位最大值。
  ///
  /// 0.65 时当前行偏下，下方待唱行明显多于上方。
  static const double maxAlignPosition = 0.65;

  /// 当前行垂直锚位默认值。
  ///
  /// 保持历史写死值 0.35（AMLL 默认偏中上），确保升级后视觉不变。
  static const double defaultAlignPosition = 0.35;

  /// 锚位滑块档位：0.15~0.65 共 50 档，步长 0.01。
  static const int alignPositionDivisions = 50;

  /// 级联错峰最大延迟下限（ms，安卓/全局基线）。
  static const double minCascadeMaxDelayMs = 100;

  /// 级联错峰最大延迟上限（ms，安卓/全局基线）。
  static const double maxCascadeMaxDelayMs = 2000;

  /// 级联错峰最大延迟默认（ms，安卓/全局基线）：越靠下的行最大"粘"这么久才回位。
  static const double defaultCascadeMaxDelayMs = 750;

  /// 级联错峰步长下限（ms，安卓/全局基线）。
  static const double minCascadeBaseStepMs = 20;

  /// 级联错峰步长上限（ms，安卓/全局基线）。
  static const double maxCascadeBaseStepMs = 200;

  /// 级联错峰步长默认（ms，安卓/全局基线）：相邻行的错峰时间间隔。
  static const double defaultCascadeBaseStepMs = 60;

  /// 级联衰减分母下限（x in 1/x，安卓/全局基线）。
  static const double minCascadeDecayX = 1.0;

  /// 级联衰减分母上限（x in 1/x，安卓/全局基线）。
  static const double maxCascadeDecayX = 2.0;

  /// 级联衰减分母默认（x in 1/x，安卓/全局基线）：每越过一行步长 × 1/x。
  static const double defaultCascadeDecayX = 1.1;

  // ============== 预启动提前量微调 ==============

  /// 预启动提前量微调下限（ms）：0 = 不微调（当前行恰在音频边界释放）。
  static const double minPreStartBiasMs = 0;

  /// 预启动提前量微调上限（ms）：300ms 足以覆盖最慢弹簧的收敛尾巴；
  /// 再大会让滚动明显早于上一行结束，观感突兀。
  static const double maxPreStartBiasMs = 300;

  /// 预启动提前量微调默认（ms）：0 = 与未引入微调时行为一致。
  ///
  /// 关闭「错峰从当前行上方开始」的预启动会把当前行释放对齐到音频边界，
  /// 但弹簧到位 ≠ 收敛：边界时刻当前行可能仍在收敛尾巴上。本值把级联
  /// 整体再提前这么多毫秒，给弹簧留出收敛时间（真机手感微调用）。
  static const double defaultPreStartBiasMs = 0;

  /// 已播字上浮高度最小值（px，安卓/全局基线）。0 = 完全不上浮。
  static const double minLiftHeightPx = 0.0;

  /// 已播字上浮高度最大值（px，安卓/全局基线）。
  ///
  /// 10px 已明显超过一行字高的十分之一量级，再大会让当前行"飘"离基线。
  static const double maxLiftHeightPx = 10.0;

  /// 已播字上浮高度默认值（px，安卓/全局基线）。
  ///
  /// 保持历史写死值 3.0（AMLL：当前字最大上浮 -3px），确保升级后视觉不变。
  /// 渲染侧取负值作为 Y 偏移（向上为负）。
  static const double defaultLiftHeightPx = 3.0;

  // ============== 已播 / 未播歌词透明度 ==============

  /// 已播歌词透明度下限（0 = 完全隐藏）。
  static const double minPlayedOpacity = 0.0;

  /// 已播歌词透明度上限（alpha 物理上限 1.0，故不做中轴对称）。
  static const double maxPlayedOpacity = 1.0;

  /// 已播歌词透明度默认值：1.0 = 原 `dynamicBrightAlpha` 满 factor 值。
  static const double defaultPlayedOpacity = 1.0;

  /// 未播歌词透明度下限（0 = 完全隐藏）。
  static const double minUnplayedOpacity = 0.0;

  /// 未播歌词透明度上限（alpha 物理上限 1.0，故不做中轴对称）。
  static const double maxUnplayedOpacity = 1.0;

  /// 未播歌词透明度默认值：0.4 = 原 `dynamicDarkAlpha` 满 factor 值。
  ///
  /// 渐隐基线取本值的一半（默认 0.2），使默认值代入新公式后逐点退化为
  /// 原 `factor*0.8+0.2` / `factor*0.2+0.2`，升级后视觉不变。
  static const double defaultUnplayedOpacity = 0.4;

  // ============== 按行距渐隐（透明度梯度） ==============

  /// 按行距渐隐总开关（默认开启）。
  static const bool defaultUseLineDistanceOpacity = true;

  /// 距离衰减系数：每远一行乘一次该倍率（默认 0.80，100% = 不衰减）。
  static const double minLineDistanceOpacityStep = 0.50;
  static const double maxLineDistanceOpacityStep = 1.00;
  static const double defaultLineDistanceOpacityStep = 0.80;

  /// 远端透明度下限：距离较远时最低保留的倍率（范围正中 = 0.25）。
  static const double minLineDistanceOpacityFloor = 0.0;
  static const double maxLineDistanceOpacityFloor = 0.50;
  static const double defaultLineDistanceOpacityFloor = 0.25;

  // ============== 副行（翻译/罗马音/注音）亮度 ==============
  //
  // 副行此前 alpha 恒为「主行档位 alpha × 0.5」，用户无法单独调节。
  // 这里给它自己的已播/未播档位，默认值取历史的 0.5 倍关系，升级后视觉不变。
  // 支持「跟随主行」开关：关闭时才用这里的绝对值，开启时保持旧行为
  //（副行 = 主行 × [auxOpacityScale]）。

  /// 副行 alpha 相对主行的倍率（历史行为，也是「跟随主行」时的口径）。
  static const double auxOpacityScale = 0.5;

  /// 副行「跟随主行亮度」默认开启（= 升级前行为）。
  static const bool defaultAuxFollowsMain = true;

  /// 副行已播亮度下限。
  static const double minAuxPlayedOpacity = 0.0;

  /// 副行已播亮度上限。
  static const double maxAuxPlayedOpacity = 1.0;

  /// 副行已播亮度默认值：主行已播 1.0 × 0.5 = 0.5（与历史观感一致）。
  static const double defaultAuxPlayedOpacity = 0.5;

  /// 副行未播亮度下限。
  static const double minAuxUnplayedOpacity = 0.0;

  /// 副行未播亮度上限。
  static const double maxAuxUnplayedOpacity = 1.0;

  /// 副行未播亮度默认值：主行未播 0.4 × 0.5 = 0.2（与历史观感一致）。
  static const double defaultAuxUnplayedOpacity = 0.2;

  // ============== Windows 便携版歌词动画参数（用户实调值即默认/中轴） ======
  //
  // 用户把便携版「歌词动画」页调到了自己满意的手感，这里把这些值固化为
  // Windows 默认值，并把滑块范围改为「以该默认值为中轴、左右尽量对称」，
  // 保证默认值落在滑条中央而不是贴着某一端（贴边会让一侧几乎无可用行程）。
  // 安卓端继续走上面的全局常量，行为完全不变。

  /// 歌词字号（默认 50px，范围 12~88 关于 50 对称）。
  ///
  /// 旧上限恰好就是 50，等于「默认值贴死右端」；这里上沿放到 88，
  /// 让 50 落在正中，两侧各留 38 的可调行程。
  static double get minFontSizeForCurrentPlatform =>
      Platform.isWindows ? 12 : minFontSize;
  static double get maxFontSizeForCurrentPlatform =>
      Platform.isWindows ? 88 : maxFontSize;
  static double get defaultFontSizeForCurrentPlatform =>
      Platform.isWindows ? 50 : _deviceDefaultFontSize;

  /// 字重（默认 900 黑体，范围 300~900）。
  ///
  /// 900 是 Flutter [FontWeight] 中歌词可用的最高档（再高会被合成加粗、
  /// 观感失真），同时 9 档步进决定滑块只能离散取值，故无法做数学居中；
  /// 用户可选范围仍是完整 300~900 全档。
  static int get minFontWeightForCurrentPlatform =>
      Platform.isWindows ? 300 : minFontWeight;
  static int get maxFontWeightForCurrentPlatform =>
      Platform.isWindows ? 900 : maxFontWeight;
  static int get defaultFontWeightForCurrentPlatform =>
      Platform.isWindows ? 900 : _deviceDefaultFontWeight;

  /// 行间距（默认 0.8×，范围 0.4~1.2 关于 0.8 对称）。
  ///
  /// 旧下限 0.5，且用户取 0.8 时同样贴边；这里把上下放宽到 0.4~1.2，
  /// 0.8 正好落在正中。下沿仍留 0.4，避免行高小到文字互相压叠。
  static double get minLineSpacingForCurrentPlatform =>
      Platform.isWindows ? 0.4 : minLineSpacing;
  static double get maxLineSpacingForCurrentPlatform =>
      Platform.isWindows ? 1.2 : maxLineSpacing;
  static double get defaultLineSpacingForCurrentPlatform =>
      Platform.isWindows ? 0.8 : _deviceDefaultLineSpacing;

  /// 非当前行缩放（Windows 默认 0.60；安卓默认 0.850，只比当前行小一号）。
  /// 上沿 1.00 是物理边界：非当前行不可大于当前行（activeScale=1.0）。
  /// 下沿放到 0 让左侧行程充足；渲染侧对 <0.01 的值做极小平滑钳制，
  /// 避免 canvas.scale(0) 导致离屏模糊矩阵退化。
  static double get minInactiveScaleForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.0 : minInactiveScale;
  static double get maxInactiveScaleForCurrentPlatform => maxInactiveScale;
  static double get defaultInactiveScaleForCurrentPlatform =>
      Platform.isWindows ? 0.60 : defaultInactiveScale;

  /// 当前行垂直锚位（默认 0.35，范围 0.05~0.65 关于 0.35 对称）。
  ///
  /// 上沿保留原全局上限 0.65（当前行偏下），下沿由 0.15 放宽到 0.05
  /// （当前行更贴近顶部），使 0.35 正好落在正中、两侧各 0.30 行程。
  static double get minAlignPositionForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.05 : minAlignPosition;
  static double get maxAlignPositionForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.65 : maxAlignPosition;
  static double get defaultAlignPositionForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.35 : defaultAlignPosition;

  /// 已播字上浮高度（默认 1.7px，范围 0.0~3.4 关于 1.7 对称）。
  static double get minLiftHeightPxForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.0 : minLiftHeightPx;
  static double get maxLiftHeightPxForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 3.4 : maxLiftHeightPx;
  static double get defaultLiftHeightPxForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1.7 : defaultLiftHeightPx;

  /// 间奏点水平起点（默认 1.5×字号，范围 0.0~3.0 关于 1.5 对称）。
  static double get minInterludeDotsStartXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.0 : minInterludeDotsStartX;
  static double get maxInterludeDotsStartXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 3.0 : maxInterludeDotsStartX;
  static double get defaultInterludeDotsStartXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1.5 : defaultInterludeDotsStartX;

  /// 间奏点半径（默认 0.18×字号，范围 0.04~0.32 关于 0.18 对称）。
  static double get minInterludeDotRadiusForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.04 : minInterludeDotRadius;
  static double get maxInterludeDotRadiusForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.32 : maxInterludeDotRadius;
  static double get defaultInterludeDotRadiusForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.18 : defaultInterludeDotRadius;

  /// 间奏点间距（默认 0.90×字号，范围 0.30~1.50 关于 0.90 对称）。
  static double get minInterludeDotSpacingForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.30 : minInterludeDotSpacing;
  static double get maxInterludeDotSpacingForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1.50 : maxInterludeDotSpacing;
  static double get defaultInterludeDotSpacingForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.90 : defaultInterludeDotSpacing;

  /// 错峰上限（默认 990ms，范围 0~1980 关于 990 对称）。
  ///
  /// 左端 0 = 完全不粘滞（负延迟与 0 语义相同，均立即释放，故无需再下探）；
  /// 右端 1980 贴近原全局上限 2000，保证两侧各 990ms 的等长行程。
  static double get minCascadeMaxDelayMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0 : minCascadeMaxDelayMs;
  static double get maxCascadeMaxDelayMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1980 : maxCascadeMaxDelayMs;
  static double get defaultCascadeMaxDelayMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 990 : defaultCascadeMaxDelayMs;

  /// 错峰步长（默认 80ms，范围 0~160 关于 80 对称）。
  ///
  /// 左端 0 = 无逐行错峰；右端 160 为加快错峰保留行程。
  static double get minCascadeBaseStepMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0 : minCascadeBaseStepMs;
  static double get maxCascadeBaseStepMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 160 : maxCascadeBaseStepMs;
  static double get defaultCascadeBaseStepMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 80 : defaultCascadeBaseStepMs;

  /// 错峰衰减（默认 1.00，范围 0.50~1.50 关于 1.00 对称）。
  ///
  /// 渲染侧用 `1/x`：x<1 时步长逐行放大（下方行更"粘"，延迟仍被
  /// cascadeMaxDelay 裁剪，不会发散）；x>1 时衰减更快。
  /// 下沿取 0.50 而非 0，避免 1/x 在 x→0 时趋于无穷。
  static double get minCascadeDecayXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 0.50 : minCascadeDecayX;
  static double get maxCascadeDecayXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1.50 : maxCascadeDecayX;
  static double get defaultCascadeDecayXForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 1.00 : defaultCascadeDecayX;

  /// 辉光固定时长（默认 500ms，范围 100~900 关于 500 对称）。
  /// 下沿从原来的 500 放宽到 100，让默认值居中而不是贴死在滑条最左端。
  static double get minGlowFixedThresholdMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 100 : minGlowFixedThresholdMs;
  static double get maxGlowFixedThresholdMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 900 : maxGlowFixedThresholdMs;
  static double get defaultGlowFixedThresholdMsForCurrentPlatform =>
      Platform.isWindows || Platform.isAndroid ? 500 : defaultGlowFixedThresholdMs;

  /// 歌词模糊强度（默认 1.0，范围 0.5~1.5 关于 1.0 对称）。
  /// 下沿保留 0.5（再小等于关闭模糊的死档）；上沿由 2.0 收到 1.5，
  /// 让默认值居中后两侧对称。
  static double get minBlurIntensityForCurrentPlatform =>
      Platform.isWindows ? 0.5 : minBlurIntensity;
  static double get maxBlurIntensityForCurrentPlatform =>
      Platform.isWindows ? 1.5 : maxBlurIntensity;
  static double get defaultBlurIntensityForCurrentPlatform => defaultBlurIntensity;

  /// 动态颜色混色比例（默认 0.15，范围 0.00~0.30 关于 0.15 对称）。
  /// 0.00 是物理下限（纯白），左侧无法再扩，故上沿收到 0.30 换取居中。
  static double get minDynamicColorMixRatioForCurrentPlatform => minDynamicColorMixRatio;
  static double get maxDynamicColorMixRatioForCurrentPlatform =>
      Platform.isWindows ? 0.30 : maxDynamicColorMixRatio;
  static double get defaultDynamicColorMixRatioForCurrentPlatform =>
      defaultDynamicColorMixRatio;

  /// 辉光强度（默认 1.0，范围 0.2~1.8 关于 1.0 对称）。
  /// 下沿保留 0.2（再小等于关掉辉光的死档）；上沿由 2.0 收到 1.8。
  static double get minGlowIntensityForCurrentPlatform => minGlowIntensity;
  static double get maxGlowIntensityForCurrentPlatform =>
      Platform.isWindows ? 1.8 : maxGlowIntensity;
  static double get defaultGlowIntensityForCurrentPlatform => defaultGlowIntensity;

  /// 辉光触发阈值系数（默认 1.2，范围 0.6~1.8 关于 1.2 对称）。
  /// 仅自适应判定模式显示；下沿放宽到 0.6（更易触发），上沿由 2.0 收到 1.8。
  static double get minGlowThresholdFactorForCurrentPlatform =>
      Platform.isWindows ? 0.6 : minGlowThresholdFactor;
  static double get maxGlowThresholdFactorForCurrentPlatform =>
      Platform.isWindows ? 1.8 : maxGlowThresholdFactor;
  static double get defaultGlowThresholdFactorForCurrentPlatform =>
      defaultGlowThresholdFactor;

  /// 级联错峰是否从当前行开始（默认 true）。
  ///
  /// - true：仅当前行及以下的行错峰跟随，当前行 delay=0，上方行不参与
  ///   「按住等错峰」，随全局滚动同步回位；
  /// - false：历史行为，从视口顶部行开始逐行累加错峰（上方行也错峰）。
  ///   关闭时当前行延迟随视口顶部位置（`_cascadeTopLine`，随视口高度/字号/
  ///   机型浮动）累加，AppleLyricsView 以预启动消除滞后：慢歌在边界前
  ///   `min(D_raw, 上限)` 进入预启动窗口，级联时间线锚定窗口起点 + 滚动
  ///   目标提前推进（当前行恰在音频边界释放、零滞后、瀑布提前可见）；
  ///   预测失效（快歌/seek/暂停）时回落为固定窗口压缩（滞后恒 3×步长）。
  static const bool defaultStaggerFromCurrentLine = true;

  /// 「歌词异步移动」默认开启（= 引入开关前 AM 的行为）。
  static const bool defaultLineStagger = true;

  /// 已播 / 未播歌词透明度：alpha 物理上限为 1.0，各平台同值，
  /// 不套用「默认值居中」约定（见 docs/lyric-animation-params.md 物理边界优先）。
  static double get minPlayedOpacityForCurrentPlatform => minPlayedOpacity;
  static double get maxPlayedOpacityForCurrentPlatform => maxPlayedOpacity;
  static double get defaultPlayedOpacityForCurrentPlatform =>
      defaultPlayedOpacity;
  static double get minUnplayedOpacityForCurrentPlatform => minUnplayedOpacity;
  static double get maxUnplayedOpacityForCurrentPlatform => maxUnplayedOpacity;
  static double get defaultUnplayedOpacityForCurrentPlatform =>
      defaultUnplayedOpacity;

  // ============== 歌词模糊强度 ==============

  /// 歌词模糊强度倍数下限。
  ///
  /// 0.5 时非当前行几乎清晰，是"关闭模糊观感"与"保留距离分级"的折中下限。
  static const double minBlurIntensity = 0.5;

  /// 歌词模糊强度倍数上限。
  ///
  /// 2.0 时最远行 sigma 达 10（原上限 5），再大会让整屏文字不可辨认，
  /// 且离屏渲染的模糊图尺寸（padding=σ×3）显著膨胀。
  static const double maxBlurIntensity = 2.0;

  /// 歌词模糊强度倍数默认值。
  ///
  /// 1.0 = 历史行为（sigma 等于距离分级值 1~5），确保升级后视觉不变。
  static const double defaultBlurIntensity = 1.0;

  // ============== 模糊等级渐变时长 ==============

  /// 过渡时长下限（ms）：低于一帧的时长没有视觉意义，也避免除零。
  static const double minBlurLevelFadeMs = 50.0;

  /// 过渡时长上限（ms）：按需求最长支持到 1s。
  static const double maxBlurLevelFadeMs = 1000.0;

  /// 过渡时长默认值（ms）。
  ///
  /// 500ms（60fps 下 30 帧）约为初版 150ms 的 3.3 倍：相邻 blurLevel
  /// 的 sigma 差通常不足 1.5px，短过渡肉眼几乎无法分辨。本值接近
  /// 范围中轴，仍留足上下调节空间。
  static const double defaultBlurLevelFadeMs = 500.0;

  // ============== 模糊褪去时长（当前行入场交接） ==============

  /// 旧模糊图褪去时长下限（ms）。
  static const double minEntryBlurFadeMs = 100.0;

  /// 褪去时长上限（ms）：按需求最长支持到 1s。
  static const double maxEntryBlurFadeMs = 1000.0;

  /// 褪去时长默认值（ms）。
  ///
  /// 600ms 是「不早于清晰层亮起」与「不让整行糊着」的折中。它只是**上限**
  /// ——若该行清晰层亮得更快，模糊层会跟着更早退完（互补关系不变）。
  static const double defaultEntryBlurFadeMs = 600.0;

  // ============== 歌词动态颜色 ==============

  /// 动态颜色混色比例下限。
  ///
  /// 0.0 = 纯白（等于关闭取色观感），用户仍可保留开关只调比例。
  static const double minDynamicColorMixRatio = 0.0;

  /// 动态颜色混色比例上限。
  ///
  /// 1.0 = 完全使用封面提取色（渲染侧仍会把明度抬到 ≥ 0.78 保证深色底可读）。
  static const double maxDynamicColorMixRatio = 1.0;

  /// 动态颜色混色比例默认值。
  ///
  /// 0.15 = 历史行为（85% 白 + 15% 封面提取色），确保升级后视觉不变。
  static const double defaultDynamicColorMixRatio = 0.15;

  /// 上方已播行是否跟随已播颜色的默认值（默认关闭 = 历史行为）。
  static const bool defaultUseAboveLinesPlayedColor = false;

  // ============== 歌词辉光强度 ==============

  /// 辉光强度倍数下限。
  ///
  /// 0.2 时辉光只剩一层极淡的光晕，接近"关闭辉光观感"但保留开关状态，
  /// 不会出现"开关开着却完全没效果"的死档。
  static const double minGlowIntensity = 0.2;

  /// 辉光强度倍数上限。
  ///
  /// 2.0 时紧贴笔画的环带 alpha 从约 0.25 提到约 0.45（实测），再高会
  /// 让白色歌词的笔画边缘过曝、与背景对比度反转。
  static const double maxGlowIntensity = 2.0;

  /// 辉光强度倍数默认值。
  ///
  /// 1.0 = 历史行为（辉光剖面按 `EmphasizeEffect.glowLevel` 原样输出），
  /// 确保升级后视觉不变。
  static const double defaultGlowIntensity = 1.0;

  // ============== 辉光字符缩放开关 ==============

  /// 辉光字符缩放开关默认值。
  ///
  /// true = 历史行为：强调字凸起时放大（最高 1.12×）并左右外扩。
  /// false = 只停掉放大与水平外扩，仍保留上浮、正弦浮层与辉光呼吸——
  /// 让不喜欢"字被顶大"的用户能保留发光但不要弹跳。
  static const bool defaultGlowCharScale = true;

  // ============== 字体柔边抗锯齿开关 ==============

  /// 歌词字体柔边抗锯齿开关默认值。
  ///
  /// false = 历史行为（字形按系统抗锯齿锐利绘制）。
  /// true = 给 AM 歌词与翻译副行的字形边缘叠加极小半径柔化，
  /// 观感更柔滑（见 `LyricLayout.paintStyle`）。
  static const bool defaultSoftEdgeAntiAlias = false;

  // ============== 间奏点（节奏点）自定义 ==============

  /// 间奏点水平起点系数下限（× 字号）。0 = 贴左边缘（与歌词左边界对齐）。
  static const double minInterludeDotsStartX = 0.0;

  /// 间奏点水平起点系数上限（× 字号）。
  ///
  /// 6em 已明显超过一行的常用字数，再大在中窄屏上会把整组点推出可视区
  /// （由 ClipRect 裁掉，等于看不见），故以此为上限。
  static const double maxInterludeDotsStartX = 6.0;

  /// 间奏点水平起点系数默认值（× 字号）。
  ///
  /// 1.5 = 历史写死值（比歌词左对齐起点右移 0.5em，让整组点视觉更居中），
  /// 确保升级后视觉不变。
  static const double defaultInterludeDotsStartX = 1.5;

  /// 单个间奏点半径系数下限（× 字号）。0.04 时点几乎是一个像素，接近"看不见"。
  static const double minInterludeDotRadius = 0.04;

  /// 单个间奏点半径系数上限（× 字号）。
  ///
  /// 0.40 时整组点直径 0.8em，仍在间奏占位行（约 2.2em 高）内不溢出。
  static const double maxInterludeDotRadius = 0.40;

  /// 单个间奏点半径系数默认值（× 字号）。
  ///
  /// 0.18 = 历史写死值（AMLL 风格：fontSize=24 时直径约 8.6px），
  /// 确保升级后视觉不变。
  static const double defaultInterludeDotRadius = 0.18;

  /// 间奏点间距系数下限（× 字号，圆心到圆心）。
  ///
  /// 0.3 时三点几乎叠成一个整体，是"合并成一坨"的下限。
  static const double minInterludeDotSpacing = 0.3;

  /// 间奏点间距系数上限（× 字号，圆心到圆心）。
  static const double maxInterludeDotSpacing = 2.5;

  /// 间奏点间距系数默认值（× 字号，圆心到圆心，安卓/全局基线）。
  ///
  /// 0.9 = 历史写死值，确保升级后视觉不变。
  static const double defaultInterludeDotSpacing = 0.9;

  // ============== 按设备类型的默认值（手机 / Pad） ==============

  /// 按设备类型的字号默认：手机 29px，Pad 40px。
  /// Windows AM 播放页默认 50px（见 [defaultFontSizeForCurrentPlatform]）。
  static double get _deviceDefaultFontSize =>
      Platform.isWindows ? 50 : (_isPadDevice() ? 40 : 29);

  /// 按设备类型的字重默认：手机半粗(w600)，Pad 黑体(w900)。
  /// Windows AM 播放页默认特粗(w900)。
  static int get _deviceDefaultFontWeight =>
      Platform.isWindows ? 900 : (_isPadDevice() ? 900 : 600);

  /// 按设备类型的行间距默认：手机 1.4x，Pad 0.9x。
  /// Windows AM 播放页默认 0.8x（见 [defaultLineSpacingForCurrentPlatform]）。
  static double get _deviceDefaultLineSpacing =>
      Platform.isWindows ? 0.8 : (_isPadDevice() ? 0.9 : 1.4);

  /// 是否 Pad 设备（物理屏幕最短边 >= 600dp），与 DeviceProvider 判断一致。
  /// 用于首次使用 / 重置时按设备类型提供差异化歌词默认值。
  static bool _isPadDevice() {
    final view = ui.PlatformDispatcher.instance.views.first;
    final size = view.physicalSize / view.devicePixelRatio;
    return size.shortestSide >= 600;
  }

  // ============== SharedPreferences keys ==============

  static const String _keyFontSize = 'lyric_font_size';
  static const String _keyTextSizeOffset = 'lyric_text_size_offset';
  static const String _keyLineSpacing = 'lyric_line_spacing';
  static const String _keyFontWeight = 'lyric_font_weight';
  static const String _keyUseGaussianBlur = 'lyric_use_gaussian_blur';
  static const String _keyBlurIntensity = 'lyric_blur_intensity';
  static const String _keyBlurLevelCrossfade =
      'lyric_blur_level_crossfade';
  static const String _keyBlurLevelFadeMs = 'lyric_blur_level_fade_ms';
  static const String _keyEarlyLineSwitch = 'lyric_early_line_switch';
  static const String _keyEntryBlurFadeMs = 'lyric_entry_blur_fade_ms';
  static const String _keyUseGlowEffect = 'lyric_use_glow_effect';
  static const String _keyGlowIntensity = 'lyric_glow_intensity';
  static const String _keyGlowCharScale = 'lyric_glow_char_scale';
  static const String _keySoftEdgeAntiAlias = 'lyric_soft_edge_antialias';
  static const String _keyUseFlowingBackground = 'lyric_use_flowing_background';
  static const String _keyFlowingBackgroundStyle =
      'lyric_flowing_background_style';
  static const String _keyPearMeshBlurScale = 'lyric_pear_mesh_blur_scale';
  static const String _keyFontSource = 'lyric_font_source';
  static const String _keyCustomFontPath = 'lyric_custom_font_path';
  static const String _keyCustomTextColor = 'lyric_custom_text_color';
  static const String _keyShowTranslation = 'lyric_show_translation';
  static const String _keyDisplayMode = 'lyric_display_mode';

  /// 注音（Ruby / 振假名）总开关。
  ///
  /// 日语歌词的汉字上方会挂一行小字读音。它是**独立于副行**的一条带子：
  /// 副行（翻译/罗马音）在正文下方，注音在正文上方，因此不能复用
  /// [_keyShowTranslation]。此前没有任何入口能关掉它，只能靠歌词源恰好不带
  /// 假名；本键补上这个开关。
  static const String _keyShowRuby = 'lyric_show_ruby';

  /// 注音默认值：**开启**（= 引入本开关前的行为，升级后观感不变）。
  static const bool defaultShowRuby = true;
  static const String _keyUseDuetLayout = 'lyric_use_duet_layout';
  static const String _keyLyricPosition = 'lyric_position';
  static const String _keyLineBalance = 'lyric_line_balance';

  /// 旧版 MD3 播放页独立的换行开关；已并入 [_keyLineBalance]，仅供迁移读取。
  static const String _legacyKeyMd3LineBalance = 'md3_lyric_line_balance';

  /// 中英文自动间距开关（P2-3）：CJK 与拉丁/数字之间插入全角空格。
  static const String _keyAutoSpace = 'lyric_auto_space';

  /// 中英文自动间距默认值：**开启**。
  ///
  /// 与 `lineBalance`（默认关）不同：自动间距是纯排版修正，不改变行数与
  /// 断行策略，只在已有文字之间插入视觉间隙，对既有用户无破坏性影响。
  static const bool defaultAutoSpace = true;
  static const String _keyEcoMode = 'lyric_eco_mode';
  static const String _keyUseDynamicLyricColor = 'lyric_dynamic_color';
  static const String _keyDynamicColorMixRatio =
      'lyric_dynamic_color_mix_ratio';
  static const String _keyAboveLinesPlayedColor =
      'lyric_above_lines_played_color';
  static const String _keyGlowThresholdFactor = 'lyric_glow_threshold_factor';
  static const String _keyGlowThresholdMode = 'lyric_glow_threshold_mode';
  static const String _keyGlowFixedThresholdMs = 'lyric_glow_fixed_threshold_ms';
  static const String _keyInactiveScale = 'lyric_inactive_scale';
  static const String _keyAlignPosition = 'lyric_align_position';
  static const String _keyCascadeMaxDelayMs = 'lyric_cascade_max_delay_ms';
  static const String _keyCascadeBaseStepMs = 'lyric_cascade_base_step_ms';
  static const String _keyCascadeDecayX = 'lyric_cascade_decay_x';
  static const String _keyPreStartBiasMs = 'lyric_prestart_bias_ms';
  static const String _keyLiftHeightPx = 'lyric_lift_height_px';
  static const String _keyLineStagger = 'lyric_line_stagger';
  static const String _keyStaggerFromCurrentLine =
      'lyric_stagger_from_current';
  static const String _keyFillMode = 'lyric_fill_mode';
  static const String _keyFillStyle = 'lyric_fill_style';
  static const String _keyGradientFillRatio = 'lyric_gradient_fill_ratio';
  static const String _keyHideLyricCredits = 'lyric_hide_credits';
  static const String _keyCreditPattern = 'lyric_credit_pattern';
  static const String _keyInterludeDotsStartX = 'lyric_interlude_dots_start_x';
  static const String _keyInterludeDotRadius = 'lyric_interlude_dot_radius';
  static const String _keyInterludeDotSpacing = 'lyric_interlude_dot_spacing';
  static const String _keyPlayedOpacity = 'lyric_played_opacity';
  static const String _keyUnplayedOpacity = 'lyric_unplayed_opacity';
  static const String _keyLineDistanceOpacity = 'lyric_line_distance_opacity';
  static const String _keyLineDistanceOpacityStep =
      'lyric_line_distance_opacity_step';
  static const String _keyLineDistanceOpacityFloor =
      'lyric_line_distance_opacity_floor';
  static const String _keyAuxScope = 'lyric_aux_scope';
  static const String _keyAuxAnim = 'lyric_aux_anim';
  // 副行亮度（P2-1/P2-2 后副行含翻译/罗马音/注音三类，统一走这两个键）
  static const String _keyAuxFollowsMain = 'lyric_aux_follows_main';
  static const String _keyAuxPlayedOpacity = 'lyric_aux_played_opacity';
  static const String _keyAuxUnplayedOpacity = 'lyric_aux_unplayed_opacity';

  // ============== 当前值 ==============

  double _fontSize = defaultFontSizeForCurrentPlatform;
  double _lineSpacing = defaultLineSpacingForCurrentPlatform;
  // 整体字号偏移（P2-8）：只缩放派生字号，不改主行字号
  double _textSizeOffset = defaultTextSizeOffset;
  int _fontWeight = defaultFontWeightForCurrentPlatform;
  bool _useGaussianBlur = false;
  // 歌词模糊强度倍数（默认 1.0 = 历史行为）
  double _blurIntensity = defaultBlurIntensityForCurrentPlatform;
  // 模糊等级交叉淡入淡出（默认关闭 = 保持原有硬切）
  bool _blurLevelCrossfade = false;
  // 交叉淡入淡出时长（ms，默认 500）
  double _blurLevelFadeMs = defaultBlurLevelFadeMs;
  // 提前换行（默认关闭 = 严格按 next.startTime 切行）
  bool _earlyLineSwitch = false;
  // 当前行入场时旧模糊图的褪去时长（ms，默认 600）
  double _entryBlurFadeMs = defaultEntryBlurFadeMs;
  bool _useGlowEffect = false;
  // 辉光强度倍数（默认 1.0 = 历史行为）
  double _glowIntensity = defaultGlowIntensityForCurrentPlatform;
  // 辉光字符缩放开关（默认开启 = 历史行为：凸起放大 + 左右外扩）
  bool _glowCharScale = defaultGlowCharScale;
  // 字体柔边抗锯齿（默认关闭 = 保持历史锐利字形）
  bool _softEdgeAntiAlias = defaultSoftEdgeAntiAlias;
  bool _useFlowingBackground = false;
  FlowingBackgroundStyle _flowingBackgroundStyle =
      FlowingBackgroundStyle.classic;
  double _pearMeshBlurScale = kPearMeshDefaultBlurScale;
  bool _useDuetLayout = false;
  // 歌词整体水平位置默认置左（与改造前的 defaultAlign 行为一致）。
  LyricPosition _lyricPosition = LyricPosition.left;
  // 平衡行换行默认关闭：保持歌词布局的原始自动换行行为。
  bool _lineBalance = false;
  // 中英文自动间距（P2-3，默认开启：纯排版修正，不改断行策略）
  bool _autoSpace = defaultAutoSpace;
  bool _showTranslation = true;
  // 注音（Ruby / 振假名）总开关，默认开启 = 引入本开关前的行为。
  bool _showRuby = defaultShowRuby;
  LyricDisplayMode _displayMode = LyricDisplayMode.translation;
  LyricFontSource _fontSource = LyricFontSource.system;
  String? _customFontPath;
  ui.Color? _customTextColor;
  // 歌词省电模式默认关闭。
  bool _ecoMode = false;
  // 动态字体颜色默认关闭，仅 AM 播放器可用。
  bool _useDynamicLyricColor = false;
  // 动态颜色混色比例（默认 0.15 = 历史行为：85% 白 + 15% 封面提取色）
  double _dynamicColorMixRatio = defaultDynamicColorMixRatioForCurrentPlatform;
  // 当前行以上的行是否跟随当前行已播颜色（默认关闭）
  bool _useAboveLinesPlayedColor = defaultUseAboveLinesPlayedColor;
  // 辉光触发阈值系数（默认 1.2）：触发阈值 = 歌词字长中位数 × 该系数
  double _glowThresholdFactor = defaultGlowThresholdFactorForCurrentPlatform;
  // 辉光触发判定模式（默认固定时长）：adaptive = BPM/字长中位数 × 系数，fixed = 固定阈值
  GlowThresholdMode _glowThresholdMode = GlowThresholdMode.fixed;
  // 辉光固定时长判定阈值（ms，默认 1000）：仅 fixed 模式生效
  double _glowFixedThresholdMs = defaultGlowFixedThresholdMsForCurrentPlatform;
  // 非当前行缩放（默认 0.850）：清晰层非当前行与 AM 模糊层共用此值
  double _inactiveScale = defaultInactiveScaleForCurrentPlatform;
  // 当前行垂直锚位（默认 0.35）：当前行中心落在视口高度的该比例处
  double _alignPosition = defaultAlignPositionForCurrentPlatform;
  // 级联错峰三参数（默认 = 当前调好的手感值）
  double _cascadeMaxDelayMs = defaultCascadeMaxDelayMsForCurrentPlatform;
  double _cascadeBaseStepMs = defaultCascadeBaseStepMsForCurrentPlatform;
  double _cascadeDecayX = defaultCascadeDecayXForCurrentPlatform;
  // 预启动提前量微调（ms）：级联比音频边界再提前这么多，给弹簧留收敛时间。
  double _preStartBiasMs = defaultPreStartBiasMs;
  // AM 歌词细节参数：已播字上浮高度（px）
  double _liftHeightPx = defaultLiftHeightPxForCurrentPlatform;
  // 级联错峰起点：true = 从当前行开始（默认），false = 从视口顶部开始（历史行为）
  bool _staggerFromCurrentLine = defaultStaggerFromCurrentLine;
  bool _lineStagger = defaultLineStagger;
  // 字内渐变模型：默认 sweep（myune 扫光移植），classic 为本仓原有观感
  LyricFillMode _fillMode = LyricFillMode.sweep;
  /// 「渐变赋色」过曝轨迹使用的取色混白比例（0~1）。
  ///
  /// 过曝曲线只出现在扫光过程中；此比例决定曲线里"取色"的浓度：
  /// 100% = 完全原取色，50% = 取色与白各半，0% = 不取色（纯白光核）。
  /// 默认 0.5（范围正中）：纯取色太鲜艳（用户 2026-11-20 反馈），
  /// 先压到 75%，随后放开 0~100 并把默认落回中轴。仅「歌词动态颜色」
  /// + 渐变赋色（wordGradient / backgroundBloom）时才由设置页展示滑块。
  static const double minGradientFillRatio = 0.0;
  static const double maxGradientFillRatio = 1.0;
  static const double defaultGradientFillRatio = 0.5;

  // 动态颜色赋色方式：默认 lineUniform（整行赋色，历史行为）；wordGradient =
  // 字内渐变直接用封面原色（不混色）过渡到白（过曝感）；backgroundBloom =
  // 背景增透：条带取当前行背后实拍背景色（提亮加饱和后供过曝曲线）。
  // 仅 AM 播放页 + 「歌词动态颜色」开启时生效。
  LyricFillStyle _fillStyle = LyricFillStyle.lineUniform;
  // 「渐变赋色」过曝轨迹的取色混白比例（默认 0.5，范围正中）
  double _gradientFillRatio = defaultGradientFillRatio;
  // 屏蔽歌词作者信息（默认关闭，对齐 EchoMusic lyricFilterEnabled）：
  // 开启后显示面剔除作词/作曲/编曲等制作名单与版权声明行，只留纯歌词。
  bool _hideLyricCredits = false;
  // 自定义过滤正则（空串 = 用 LyricCreditFilter.defaultPattern）。
  String _creditPattern = '';
  // AM 间奏点（节奏点）自定义：水平起点 / 单点半径 / 间距，均为 × 字号系数。
  // 默认值 = 历史写死值，升级用户视觉不变。
  double _interludeDotsStartX = defaultInterludeDotsStartX;
  double _interludeDotRadius = defaultInterludeDotRadius;
  double _interludeDotSpacing = defaultInterludeDotSpacingForCurrentPlatform;
  // 已播 / 未播歌词透明度（满 factor 时的目标 alpha，默认复刻历史观感）
  double _playedOpacity = defaultPlayedOpacityForCurrentPlatform;
  double _unplayedOpacity = defaultUnplayedOpacityForCurrentPlatform;
  // 按行距渐隐（非当前行的附加透明度梯度）
  bool _useLineDistanceOpacity = defaultUseLineDistanceOpacity;
  double _lineDistanceOpacityStep = defaultLineDistanceOpacityStep;
  double _lineDistanceOpacityFloor = defaultLineDistanceOpacityFloor;
  // 副行亮度：默认跟随主行（= 历史行为：副行 = 主行 × 0.5）
  bool _auxFollowsMain = defaultAuxFollowsMain;
  double _auxPlayedOpacity = defaultAuxPlayedOpacity;
  double _auxUnplayedOpacity = defaultAuxUnplayedOpacity;
  // 副行（翻译 / 罗马音）显示范围（默认仅当前行 = 引入本设置前的观感）
  LyricAuxScope _auxScope = LyricAuxScope.currentLine;
  // 副行动画（默认翻转 = 引入本设置前的观感）
  LyricAuxAnim _auxAnim = LyricAuxAnim.flip;
  // 运行时加载成功后填充的 family（仅 custom 模式且加载成功时非 null）
  String? _loadedCustomFontFamily;
  bool _loaded = false;

  double get fontSize => _fontSize;
  double get lineSpacing => _lineSpacing;

  /// 整体字号偏移（px，范围 [minTextSizeOffset]~[maxTextSizeOffset]，默认 0）。
  double get textSizeOffset => _textSizeOffset;

  /// 副行字号的整体缩放比（P2-8）。
  ///
  /// 对应 LyricKt `scaleTextSize` 的 `(baseMain + offset) / baseMain`：
  /// offset 为 0 时返回 1.0（调用方可用它做零开销早退），负数缩小、正数放大。
  /// 下限 [minTextSizeScale]，避免副行跌破可读下限。
  ///
  /// 只作用于**歌词副行**；间奏点等独立元素不在此链路内。
  double get textSizeScale {
    if (_textSizeOffset == 0 || _fontSize <= 0) return 1.0;
    final double scale = (_fontSize + _textSizeOffset) / _fontSize;
    return scale < minTextSizeScale ? minTextSizeScale : scale;
  }

  /// 歌词字重（FontWeight.value 数值，范围 [minFontWeight]~[maxFontWeight]）。
  int get fontWeightValue => _fontWeight;

  /// 歌词字重对应 [FontWeight]（供 TextStyle 使用）。
  FontWeight get fontWeight => FontWeight(_fontWeight);
  bool get useGaussianBlur => _useGaussianBlur;

  /// 歌词模糊强度倍数（范围 [minBlurIntensity]~[maxBlurIntensity]）。
  ///
  /// 非当前行模糊图的 sigma = 距离分级值 × 本倍数，见
  /// AppleLyricsView._blurGeometry。倍数保持"离当前行越远越糊"的相对关系。
  double get blurIntensity => _blurIntensity;

  /// 切行时不同模糊等级的图用透明度交叉淡入淡出（默认关闭）。
  ///
  /// 关闭时旧图仍按原逻辑立即 dispose 并替换，渲染结果逐像素不变；
  /// 开启时额外保留一批旧位图约 150ms，见 AppleLyricsView._buildBlurLayers。
  bool get blurLevelCrossfade => _blurLevelCrossfade;

  /// 模糊等级交叉淡入淡出的时长（ms），由「动画细节」页滑块调节。
  ///
  /// **不进动画预设参数表**：与渐变切换开关同属「效果细节」，
  /// 切换预设不应把用户调好的时长覆盖掉；`animationValueKeys`
  /// 的 20 项契约由 lyric_animation_preset_store_test.dart 钉住。
  double get blurLevelFadeMs => _blurLevelFadeMs;

  /// 「提前换行」：当前行逐字完成后预先把布局/滚动换到下一行，
  /// 但冻结清晰层与缩放，等真实音频边界（字内渐变开始）才激活。
  /// 默认关闭；仅 KRC 逐字行生效，LRC 保持原行为。
  bool get earlyLineSwitch => _earlyLineSwitch;

  /// 当前行入场时旧模糊图的褪去时长（ms）。
  ///
  /// 只是**上限**：清晰层如果亮得更快，模糊层会跟着更早退完（两者互补）。
  /// **不进动画预设参数表**（与「模糊等级渐变切换」同属效果细节，
  /// `animationValueKeys` 的 20 项契约由 lyric_animation_preset_store_test 钉住）。
  double get entryBlurFadeMs => _entryBlurFadeMs;

  bool get useGlowEffect => _useGlowEffect;

  /// 歌词辉光强度倍数（范围 [minGlowIntensity]~[maxGlowIntensity]）。
  ///
  /// 辉光层每帧的 alpha = `EmphasizeState.glowLevel × 本倍数`（clamp 到 1.0），
  /// 只影响亮度、不改剖面半径，保证"贴笔画"的光形不随强度变形。
  double get glowIntensity => _glowIntensity;

  /// 辉光字符缩放开关（默认 true = 历史行为）。
  ///
  /// 只控制强调字凸起时的**放大**（`EmphasizeState.scale`）与**水平外扩**
  /// （`EmphasizeState.offsetXEm`）。关闭后字符尺寸与横向位置不变，
  /// 上浮（`offsetYEm`）、正弦浮层（`floatYEm`）与辉光亮度（`glowLevel`）
  /// 全部保留——发光仍在，只是不再"顶大"。
  bool get useGlowCharScale => _glowCharScale;

  /// 字体柔边抗锯齿开关（默认关闭 = 历史锐利字形）。
  ///
  /// 开启后 AM 歌词主文本与翻译/罗马音副行的字形边缘改用极小半径
  /// `MaskFilter.blur` 柔化，观感更柔滑；关闭时绘制路径与改造前逐像素一致。
  bool get softEdgeAntiAlias => _softEdgeAntiAlias;
  bool get useFlowingBackground => _useFlowingBackground;

  /// 动态流光背景样式（默认 [FlowingBackgroundStyle.classic]）。
  FlowingBackgroundStyle get flowingBackgroundStyle => _flowingBackgroundStyle;

  /// 梨形网格背景模糊强度倍率（默认 [kPearMeshDefaultBlurScale]，范围
  /// [kPearMeshMinBlurScale] ~ [kPearMeshMaxBlurScale]）。
  double get pearMeshBlurScale => _pearMeshBlurScale;

  /// 模糊倍率合法值：非有限/越界输入钳位或回退默认值。
  static double clampPearMeshBlurScale(double value) {
    if (!value.isFinite) return kPearMeshDefaultBlurScale;
    return value
        .clamp(kPearMeshMinBlurScale, kPearMeshMaxBlurScale)
        .toDouble();
  }
  bool get useDuetLayout => _useDuetLayout;

  /// 歌词整体水平位置（默认 [LyricPosition.left]）。
  ///
  /// 仅在 [useDuetLayout] 关闭时生效；对唱开启时逐行对齐优先。
  LyricPosition get lyricPosition => _lyricPosition;

  /// 平衡行换行是否开启（默认关闭；AM 与 MD3 播放页共用）。
  ///
  /// 开启后长歌词行的断点由 `LyricWrapPlanner` 用 DP 求「各行宽度最均匀」的方案；
  /// 关闭则退回旧的「累加宽度超可用宽即换行」贪心（行为与改造前逐字一致）。
  bool get lineBalance => _lineBalance;

  /// 中英文自动间距是否开启（P2-3，默认开启）。
  ///
  /// 开启后在 CJK 与拉丁/数字之间插入全角空格（视觉压缩到 0.125em），
  /// 让「我 love 你」这类混排行有 Apple Music 式的呼吸感。
  /// 只在行文本生成层生效，测宽与绘制同源，**不改变源歌词文本**。
  bool get autoSpace => _autoSpace;
  bool get showTranslation => _showTranslation;

  /// 注音（Ruby / 振假名）总开关。关闭后注音带高度为 0、不绘制注音，
  /// 行距同步收紧；正文逐像素不变。
  bool get showRuby => _showRuby;
  LyricDisplayMode get displayMode => _displayMode;

  /// 副行（翻译 / 罗马音）显示范围，AM 与 MD3 两张播放页共用。
  LyricAuxScope get auxScope => _auxScope;

  /// 翻译副行出入场动画模式（默认翻转，可切淡入）。
  LyricAuxAnim get auxAnim => _auxAnim;
  LyricFontSource get fontSource => _fontSource;
  String? get customFontPath => _customFontPath;
  ui.Color? get customTextColor => _customTextColor;

  /// 歌词省电模式是否开启（默认关闭）。
  bool get ecoMode => _ecoMode;

  /// 歌词动态字体颜色是否开启（默认关闭）。
  ///
  /// M3E 播放页开启后，页内所有主题色也一并取自封面（见 PlayerCoverTheme）。
  bool get useDynamicLyricColor => _useDynamicLyricColor;

  /// 动态颜色混色比例（范围 [minDynamicColorMixRatio]~[maxDynamicColorMixRatio]）。
  ///
  /// 当前行歌词颜色 = 白色与封面提取色按该比例混色，再把明度抬到 ≥ 0.78
  /// （保留色相与饱和度）保证深色背景可读。默认 0.15 = 历史观感。
  double get dynamicColorMixRatio => _dynamicColorMixRatio;

  /// 当前行以上的行是否使用与当前行已播字相同的颜色（默认关闭）。
  ///
  /// 开启后「已播行」不再用主题默认歌词色，而是复用当前行的高亮色
  /// （含高斯模糊层）；颜色来源仍由 [useDynamicLyricColor] /
  /// [customTextColor] 决定，两者都未启用时本开关无视觉变化。
  bool get useAboveLinesPlayedColor => _useAboveLinesPlayedColor;

  /// 辉光触发阈值系数（范围 [minGlowThresholdFactor]~[maxGlowThresholdFactor]）。
  ///
  /// 触发阈值 = 歌词字长中位数 × 该系数；系数越小越容易触发辉光。
  double get glowThresholdFactor => _glowThresholdFactor;

  /// 辉光触发判定模式（默认 [GlowThresholdMode.fixed]）。
  ///
  /// [GlowThresholdMode.adaptive] = 原有判定（BPM/字长中位数 × 系数），
  /// [GlowThresholdMode.fixed] = 固定时长判定（[glowFixedThresholdMs]）。
  GlowThresholdMode get glowThresholdMode => _glowThresholdMode;

  /// 辉光固定时长判定阈值（ms，范围 [minGlowFixedThresholdMs]~
  /// [maxGlowFixedThresholdMs]）。仅 [glowThresholdMode] 为 fixed 时生效。
  double get glowFixedThresholdMs => _glowFixedThresholdMs;

  /// 非当前行缩放（范围 [minInactiveScale]~[maxInactiveScale]）。
  ///
  /// 清晰层非当前行的 canvas.scale 与 AM 歌词模糊层离屏渲染缩放共用此值，
  /// 因此调节后两层始终严格重合，改变的只是背景行相对当前行的后退程度。
  double get inactiveScale => _inactiveScale;

  /// 当前行垂直锚位（范围 [minAlignPosition]~[maxAlignPosition]）。
  ///
  /// 滚动目标公式 `targetY = -(lineTop + lineHeight/2 - viewportHeight × 本值)`，
  /// 即当前行中心停在视口高度的该比例处。
  double get alignPosition => _alignPosition;

  /// 级联错峰最大延迟（ms）。范围 [minCascadeMaxDelayMs]~[maxCascadeMaxDelayMs]。
  double get cascadeMaxDelayMs => _cascadeMaxDelayMs;

  /// 级联错峰步长（ms）。范围 [minCascadeBaseStepMs]~[maxCascadeBaseStepMs]。
  double get cascadeBaseStepMs => _cascadeBaseStepMs;

  /// 级联衰减分母（x in 1/x）。范围 [minCascadeDecayX]~[maxCascadeDecayX]。
  double get cascadeDecayX => _cascadeDecayX;

  /// 级联衰减因子（已折算 1/x）。供推进循环直接用。
  double get cascadeStepDecay => 1.0 / _cascadeDecayX;

  /// 预启动提前量微调（ms）。范围 [minPreStartBiasMs]~[maxPreStartBiasMs]。
  ///
  /// 仅关闭「错峰从当前行上方开始」的预启动路径消费：级联释放整体比音频
  /// 边界再提前本值，给当前行弹簧留出收敛时间（0 = 恰在边界释放）。
  double get preStartBiasMs => _preStartBiasMs;

  /// 已播字上浮高度（px，范围 [minLiftHeightPx]~[maxLiftHeightPx]）。
  ///
  /// 当前行中"已唱过"的字（word 索引小于当前演唱字）稳定停留在这个上浮量上，
  /// 未唱字保持 0；渲染侧使用的 Y 偏移为其负值。
  double get liftHeightPx => _liftHeightPx;

  /// 切行时各行是否先后错开移动（AM 与 MD3 共用）；false = 整体同步移动。
  bool get lineStagger => _lineStagger;

  /// 级联错峰是否从当前行开始（默认 true）。
  bool get staggerFromCurrentLine => _staggerFromCurrentLine;
  LyricFillMode get fillMode => _fillMode;

  /// 动态颜色赋色方式（默认 [LyricFillStyle.lineUniform]）。
  ///
  /// 仅在「歌词动态颜色」开启且为 AM 播放页时由设置页展示下拉；
  /// [LyricFillStyle.wordGradient] 时当前行字内渐变直接用**未经混色的
  /// 封面取色**过渡到纯白（不随混色比例改变）；
  /// [LyricFillStyle.backgroundBloom]（背景增透）时条带取色源改为当前行
  /// 背后的实拍背景色（提亮加饱和后供过曝曲线），见
  /// `lib/widgets/apple_lyrics/utils/lyric_bg_bloom.dart`。
  LyricFillStyle get fillStyle => _fillStyle;

  /// 「渐变赋色」过曝轨迹的取色混白比例（范围 [minGradientFillRatio]~
  /// [maxGradientFillRatio]，默认 0.5）。
  ///
  /// 过曝曲线（扫光带内封色→白）里"取色"的浓度：100% = 完全原取色，
  /// 50% = 取色与白各半，0% = 不取色（过曝光斑纯白）。未播区不受它影响
  /// ——那里保持原有混色。
  double get gradientFillRatio => _gradientFillRatio;

  /// 屏蔽歌词作者信息是否开启（默认关闭）。
  ///
  /// 开启后各歌词显示面（播放页 / 桌面悬浮窗 / 锁屏 / 车机）按
  /// `LyricCreditFilter` 剔除制作名单与版权声明行，只显示纯歌词。
  bool get hideLyricCredits => _hideLyricCredits;

  /// 自定义过滤正则（空串 = 内置默认模式，见 `LyricCreditFilter.defaultPattern`）。
  String get creditPattern => _creditPattern;

  /// 间奏点水平起点系数（× 字号，范围 [minInterludeDotsStartX]~[maxInterludeDotsStartX]）。
  ///
  /// 整组 3 个点的左边缘 x = fontSize × 本值（相对视口左缘）。默认 1.5 =
  /// 历史写死值（歌词左边界 1em 再右移 0.5em）。
  double get interludeDotsStartX => _interludeDotsStartX;

  /// 单个间奏点半径系数（× 字号，范围 [minInterludeDotRadius]~[maxInterludeDotRadius]）。
  double get interludeDotRadius => _interludeDotRadius;

  /// 间奏点间距系数（× 字号，圆心到圆心，范围
  /// [minInterludeDotSpacing]~[maxInterludeDotSpacing]）。
  double get interludeDotSpacing => _interludeDotSpacing;

  /// 已播歌词透明度（满 factor 时的亮态 alpha，范围
  /// [minPlayedOpacity]~[maxPlayedOpacity]）。
  ///
  /// 作用于当前行已唱过的字（GRADIENT 亮态）与整行高亮；渐变基线由
  /// [unplayedOpacity] 推导，保留随行缩放的 factor 联动。
  double get playedOpacity => _playedOpacity;

  /// 副行是否**跟随主行亮度**（默认 true = 历史行为，副行 = 主行 × 0.5）。
  ///
  /// 关闭后改用 [auxPlayedOpacity] / [auxUnplayedOpacity] 的绝对值，
  /// 于是翻译、罗马音、注音这三类副行都能单独调节明暗。
  bool get auxFollowsMain => _auxFollowsMain;

  /// 副行已播亮度（仅 [auxFollowsMain] 为 false 时生效，范围
  /// [minAuxPlayedOpacity]~[maxAuxPlayedOpacity]）。
  double get auxPlayedOpacity => _auxPlayedOpacity;

  /// 副行未播亮度（仅 [auxFollowsMain] 为 false 时生效，范围
  /// [minAuxUnplayedOpacity]~[maxAuxUnplayedOpacity]）。
  double get auxUnplayedOpacity => _auxUnplayedOpacity;

  /// 副行实际使用的已播 / 未播 alpha（渲染侧唯一入口）。
  ///
  /// - 跟随主行 → 主行档位 × [auxOpacityScale]（历史行为）；
  /// - 不跟随 → 直接用副行自己的绝对值。
  double get effectiveAuxPlayedAlpha =>
      _auxFollowsMain ? playedOpacity * auxOpacityScale : _auxPlayedOpacity;

  double get effectiveAuxUnplayedAlpha =>
      _auxFollowsMain ? unplayedOpacity * auxOpacityScale : _auxUnplayedOpacity;

  /// 未播歌词透明度（满 factor 时的暗态 alpha，范围
  /// [minUnplayedOpacity]~[maxUnplayedOpacity]）。
  ///
  /// 作用于当前行未唱的字（GRADIENT 暗态）与非当前行整行（SOLID）。
  double get unplayedOpacity => _unplayedOpacity;

  /// 是否启用按行距渐隐（默认开启）。
  bool get useLineDistanceOpacity => _useLineDistanceOpacity;

  /// 距离衰减系数（每远一行乘一次，范围
  /// [minLineDistanceOpacityStep]~[maxLineDistanceOpacityStep]）。
  double get lineDistanceOpacityStep => _lineDistanceOpacityStep;

  /// 远端透明度下限（范围
  /// [minLineDistanceOpacityFloor]~[maxLineDistanceOpacityFloor]）。
  double get lineDistanceOpacityFloor => _lineDistanceOpacityFloor;

  /// 自定义字体（[LyricFontSource.custom]）是否加载成功。
  ///
  /// 面板提示「已应用自定义字体 / 字体加载失败」必须用它：
  /// [effectiveFontFamily] 在 Windows 的 system 档也非 null（内置 KuPodMusicDiskSans 字体），
  /// 用它判断会把「回落到默认字体」误报成「自定义字体已生效」。
  bool get customFontLoaded => _loadedCustomFontFamily != null;

  /// 当前生效的 fontFamily（传给 TextPainter 的 TextStyle）：
  /// - [LyricFontSource.system]：Windows 返回内置 KuPodMusicDiskSans 字体（与全局 UI 同族，
  ///   否则「还原所有设置」后歌词会掉到引擎兜底字形）；其他平台返回 null，
  ///   让 Flutter 走系统字体链
  /// - [LyricFontSource.bundled]：已废弃（内置 SimHei 已移除），等同 system
  /// - [LyricFontSource.custom]：返回 [_loadedCustomFontFamily]，
  ///   加载失败时降级为对应平台默认字体（Windows = 内置 KuPodMusicDiskSans 字体）
  String? get effectiveFontFamily {
    switch (_fontSource) {
      case LyricFontSource.system:
      case LyricFontSource.bundled:
        return WindowsDefaultFont.loadedFamily;
      case LyricFontSource.custom:
        return _loadedCustomFontFamily ?? WindowsDefaultFont.loadedFamily;
    }
  }

  /// 计算实际行高系数。
  ///
  /// 公式：`actualLineHeight = (fontSize / defaultFontSize) * lineSpacing`
  /// 例如：
  /// - fontSize=15, lineSpacing=1.5 → (15/15)*1.5 = 1.5
  /// - fontSize=15, lineSpacing=1.0 → (15/15)*1.0 = 1.0
  /// - fontSize=20, lineSpacing=1.0 → (20/15)*1.0 ≈ 1.33
  double get lineHeightMultiplier =>
      (_fontSize / defaultFontSize) * _lineSpacing;

  /// 读取换行开关，并迁移旧 MD3 播放页的独立开关（两套已合并）。
  ///
  /// AM 从未设置过时沿用旧 MD3 开关的选择；迁移后删除旧 key，只发生一次。
  @visibleForTesting
  static Future<bool> readLineBalance(SharedPreferences prefs) async {
    final bool? legacy = prefs.getBool(_legacyKeyMd3LineBalance);
    final bool value = prefs.getBool(_keyLineBalance) ?? legacy ?? false;
    if (legacy != null) {
      await prefs.setBool(_keyLineBalance, value);
      await prefs.remove(_legacyKeyMd3LineBalance);
    }
    return value;
  }

  /// 从 SharedPreferences 加载。App 启动时调用一次。
  Future<void> load() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    // 首次使用（key 不存在）时按设备类型提供差异化默认：
    // 手机 29px/半粗(600)/1.4x；Pad 40px/黑体(900)/0.9x。
    // 用户后续手动调整后会持久化，届时尊重用户设置。
    _fontSize = (prefs.getDouble(_keyFontSize) ??
            defaultFontSizeForCurrentPlatform)
        .clamp(minFontSizeForCurrentPlatform, maxFontSizeForCurrentPlatform);
    _lineSpacing =
        (prefs.getDouble(_keyLineSpacing) ??
                defaultLineSpacingForCurrentPlatform)
            .clamp(minLineSpacingForCurrentPlatform,
                maxLineSpacingForCurrentPlatform);
    _textSizeOffset =
        (prefs.getDouble(_keyTextSizeOffset) ?? defaultTextSizeOffset)
            .clamp(minTextSizeOffset, maxTextSizeOffset);
    _fontWeight =
        (prefs.getInt(_keyFontWeight) ?? defaultFontWeightForCurrentPlatform)
            .clamp(minFontWeightForCurrentPlatform,
                maxFontWeightForCurrentPlatform);
    _useGaussianBlur = prefs.getBool(_keyUseGaussianBlur) ?? false;
    _blurLevelCrossfade = prefs.getBool(_keyBlurLevelCrossfade) ?? false;
    _blurLevelFadeMs = (prefs.getDouble(_keyBlurLevelFadeMs) ??
            defaultBlurLevelFadeMs)
        .clamp(minBlurLevelFadeMs, maxBlurLevelFadeMs);
    _earlyLineSwitch = prefs.getBool(_keyEarlyLineSwitch) ?? false;
    _entryBlurFadeMs = (prefs.getDouble(_keyEntryBlurFadeMs) ??
            defaultEntryBlurFadeMs)
        .clamp(minEntryBlurFadeMs, maxEntryBlurFadeMs);
    _blurIntensity =
        (prefs.getDouble(_keyBlurIntensity) ??
                defaultBlurIntensityForCurrentPlatform)
            .clamp(minBlurIntensityForCurrentPlatform,
                maxBlurIntensityForCurrentPlatform);
    _useGlowEffect = prefs.getBool(_keyUseGlowEffect) ?? false;
    _glowIntensity =
        (prefs.getDouble(_keyGlowIntensity) ??
                defaultGlowIntensityForCurrentPlatform)
            .clamp(minGlowIntensityForCurrentPlatform,
                maxGlowIntensityForCurrentPlatform);
    _glowCharScale =
        prefs.getBool(_keyGlowCharScale) ?? defaultGlowCharScale;
    _softEdgeAntiAlias = prefs.getBool(_keySoftEdgeAntiAlias) ??
        defaultSoftEdgeAntiAlias;
    _useFlowingBackground = prefs.getBool(_keyUseFlowingBackground) ?? false;
    _flowingBackgroundStyle = flowingBackgroundStyleFromName(
        prefs.getString(_keyFlowingBackgroundStyle));
    _pearMeshBlurScale = clampPearMeshBlurScale(
        prefs.getDouble(_keyPearMeshBlurScale) ?? kPearMeshDefaultBlurScale);
    _useDuetLayout = prefs.getBool(_keyUseDuetLayout) ?? false;
    _lyricPosition =
        lyricPositionFromName(prefs.getString(_keyLyricPosition));
    _lineBalance = await readLineBalance(prefs);
    _autoSpace = prefs.getBool(_keyAutoSpace) ?? defaultAutoSpace;
    _showTranslation = prefs.getBool(_keyShowTranslation) ?? true;
    _showRuby = prefs.getBool(_keyShowRuby) ?? defaultShowRuby;
    _displayMode = _displayModeFromName(prefs.getString(_keyDisplayMode));
    _auxScope = auxScopeFromName(prefs.getString(_keyAuxScope));
    _auxAnim = auxAnimFromName(prefs.getString(_keyAuxAnim));
    _fontSource = _fontSourceFromName(prefs.getString(_keyFontSource));
    _customFontPath = prefs.getString(_keyCustomFontPath);
    final colorValue = prefs.getInt(_keyCustomTextColor);
    _customTextColor = colorValue == null ? null : ui.Color(colorValue);
    _ecoMode = prefs.getBool(_keyEcoMode) ?? _defaultEcoMode();
    _useDynamicLyricColor = prefs.getBool(_keyUseDynamicLyricColor) ?? false;
    _dynamicColorMixRatio =
        (prefs.getDouble(_keyDynamicColorMixRatio) ??
                defaultDynamicColorMixRatioForCurrentPlatform)
            .clamp(minDynamicColorMixRatioForCurrentPlatform,
                maxDynamicColorMixRatioForCurrentPlatform);
    _useAboveLinesPlayedColor =
        prefs.getBool(_keyAboveLinesPlayedColor) ??
            defaultUseAboveLinesPlayedColor;
    _glowThresholdFactor =
        (prefs.getDouble(_keyGlowThresholdFactor) ??
                defaultGlowThresholdFactorForCurrentPlatform)
            .clamp(minGlowThresholdFactorForCurrentPlatform,
                maxGlowThresholdFactorForCurrentPlatform);
    _glowThresholdMode = _glowThresholdModeFromName(
        prefs.getString(_keyGlowThresholdMode));
    _glowFixedThresholdMs =
        (prefs.getDouble(_keyGlowFixedThresholdMs) ??
                defaultGlowFixedThresholdMsForCurrentPlatform)
            .clamp(minGlowFixedThresholdMsForCurrentPlatform,
                maxGlowFixedThresholdMsForCurrentPlatform);
    _inactiveScale = (prefs.getDouble(_keyInactiveScale) ??
            defaultInactiveScaleForCurrentPlatform)
        .clamp(minInactiveScaleForCurrentPlatform,
            maxInactiveScaleForCurrentPlatform);
    _alignPosition =
        (prefs.getDouble(_keyAlignPosition) ??
                defaultAlignPositionForCurrentPlatform)
            .clamp(minAlignPositionForCurrentPlatform,
                maxAlignPositionForCurrentPlatform);
    _cascadeMaxDelayMs =
        (prefs.getDouble(_keyCascadeMaxDelayMs) ??
                defaultCascadeMaxDelayMsForCurrentPlatform)
            .clamp(minCascadeMaxDelayMsForCurrentPlatform,
                maxCascadeMaxDelayMsForCurrentPlatform);
    _cascadeBaseStepMs =
        (prefs.getDouble(_keyCascadeBaseStepMs) ??
                defaultCascadeBaseStepMsForCurrentPlatform)
            .clamp(minCascadeBaseStepMsForCurrentPlatform,
                maxCascadeBaseStepMsForCurrentPlatform);
    _cascadeDecayX =
        (prefs.getDouble(_keyCascadeDecayX) ??
                defaultCascadeDecayXForCurrentPlatform)
            .clamp(minCascadeDecayXForCurrentPlatform,
                maxCascadeDecayXForCurrentPlatform);
    _preStartBiasMs =
        (prefs.getDouble(_keyPreStartBiasMs) ?? defaultPreStartBiasMs)
            .clamp(minPreStartBiasMs, maxPreStartBiasMs);
    _liftHeightPx =
        (prefs.getDouble(_keyLiftHeightPx) ??
                defaultLiftHeightPxForCurrentPlatform)
            .clamp(minLiftHeightPxForCurrentPlatform,
                maxLiftHeightPxForCurrentPlatform);
    _lineStagger = prefs.getBool(_keyLineStagger) ?? defaultLineStagger;
    _staggerFromCurrentLine =
        prefs.getBool(_keyStaggerFromCurrentLine) ??
            defaultStaggerFromCurrentLine;
    _fillMode = _fillModeFromName(prefs.getString(_keyFillMode));
    _fillStyle = _fillStyleFromName(prefs.getString(_keyFillStyle));
    _gradientFillRatio =
        (prefs.getDouble(_keyGradientFillRatio) ??
                defaultGradientFillRatio)
            .clamp(minGradientFillRatio, maxGradientFillRatio);
    _hideLyricCredits = prefs.getBool(_keyHideLyricCredits) ?? false;
    _creditPattern = prefs.getString(_keyCreditPattern) ?? '';
    _interludeDotsStartX =
        (prefs.getDouble(_keyInterludeDotsStartX) ??
                defaultInterludeDotsStartXForCurrentPlatform)
            .clamp(minInterludeDotsStartXForCurrentPlatform,
                maxInterludeDotsStartXForCurrentPlatform);
    _interludeDotRadius =
        (prefs.getDouble(_keyInterludeDotRadius) ??
                defaultInterludeDotRadiusForCurrentPlatform)
            .clamp(minInterludeDotRadiusForCurrentPlatform,
                maxInterludeDotRadiusForCurrentPlatform);
    _interludeDotSpacing =
        (prefs.getDouble(_keyInterludeDotSpacing) ??
                defaultInterludeDotSpacingForCurrentPlatform)
            .clamp(minInterludeDotSpacingForCurrentPlatform,
                maxInterludeDotSpacingForCurrentPlatform);
    _playedOpacity =
        (prefs.getDouble(_keyPlayedOpacity) ??
                defaultPlayedOpacityForCurrentPlatform)
            .clamp(minPlayedOpacityForCurrentPlatform,
                maxPlayedOpacityForCurrentPlatform);
    _unplayedOpacity =
        (prefs.getDouble(_keyUnplayedOpacity) ??
                defaultUnplayedOpacityForCurrentPlatform)
            .clamp(minUnplayedOpacityForCurrentPlatform,
                maxUnplayedOpacityForCurrentPlatform);
    _useLineDistanceOpacity =
        prefs.getBool(_keyLineDistanceOpacity) ??
            defaultUseLineDistanceOpacity;
    _lineDistanceOpacityStep =
        (prefs.getDouble(_keyLineDistanceOpacityStep) ??
                defaultLineDistanceOpacityStep)
            .clamp(minLineDistanceOpacityStep, maxLineDistanceOpacityStep);
    _lineDistanceOpacityFloor =
        (prefs.getDouble(_keyLineDistanceOpacityFloor) ??
                defaultLineDistanceOpacityFloor)
            .clamp(minLineDistanceOpacityFloor, maxLineDistanceOpacityFloor);
    // 副行亮度（默认跟随主行；关闭后才用绝对值）
    _auxFollowsMain = prefs.getBool(_keyAuxFollowsMain) ?? defaultAuxFollowsMain;
    _auxPlayedOpacity = (prefs.getDouble(_keyAuxPlayedOpacity) ??
            defaultAuxPlayedOpacity)
        .clamp(minAuxPlayedOpacity, maxAuxPlayedOpacity);
    _auxUnplayedOpacity = (prefs.getDouble(_keyAuxUnplayedOpacity) ??
            defaultAuxUnplayedOpacity)
        .clamp(minAuxUnplayedOpacity, maxAuxUnplayedOpacity);
    _loaded = true;
    notifyListeners();
    // 若已配置自定义字体，立即尝试加载（Fire-and-forget，加载完成后会 notifyListeners）
    if (_fontSource == LyricFontSource.custom) {
      await _tryLoadCustomFont();
    }
  }

  /// 高刷新率设备（>90Hz）默认开启歌词省电模式。
  ///
  /// 逐字歌词按 60fps 推进与满帧观感一致，但满帧会让 UI/Raster 线程
  /// 每帧全量重绘歌词层。跟手拖动/惯性期间仍会解锁满帧
  /// （见 AppleLyricsView._syncEcoDriver），不影响手感。
  /// 取不到刷新率（测试环境、早期启动）时保持历史默认：关闭。
  static bool _defaultEcoMode() {
    // 仅移动端按刷新率自动开启：测试宿主与桌面端保持历史默认，
    // 避免改变测试语义与桌面端行为。
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return false;
    }
    for (final ui.Display display in ui.PlatformDispatcher.instance.displays) {
      final double rate = display.refreshRate;
      if (rate.isFinite && rate > 90) return true;
    }
    return false;
  }

  /// 设置字号并持久化。会触发 [notifyListeners]。
  Future<void> setFontSize(double size) async {
    final clamped = size.clamp(
        minFontSizeForCurrentPlatform, maxFontSizeForCurrentPlatform);
    if (clamped == _fontSize) return;
    _fontSize = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyFontSize, _fontSize);
  }

  /// 设置整体字号偏移并持久化（P2-8）。
  ///
  /// 只影响派生字号（副行 / 间奏点 / 背景行），主行字号仍由 [setFontSize] 控制。
  Future<void> setTextSizeOffset(double offset) async {
    final clamped = offset.clamp(minTextSizeOffset, maxTextSizeOffset);
    if (clamped == _textSizeOffset) return;
    _textSizeOffset = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyTextSizeOffset, _textSizeOffset);
  }

  /// 设置行间距系数并持久化。
  Future<void> setLineSpacing(double spacing) async {
    final clamped = spacing.clamp(
        minLineSpacingForCurrentPlatform, maxLineSpacingForCurrentPlatform);
    if (clamped == _lineSpacing) return;
    _lineSpacing = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyLineSpacing, _lineSpacing);
  }

  /// 设置字重并持久化。会触发 [notifyListeners]。
  Future<void> setFontWeight(int value) async {
    final clamped = value.clamp(
        minFontWeightForCurrentPlatform, maxFontWeightForCurrentPlatform);
    if (clamped == _fontWeight) return;
    _fontWeight = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyFontWeight, _fontWeight);
  }

  /// 设置高斯模糊开关并持久化。
  Future<void> setUseGaussianBlur(bool enabled) async {
    if (_useGaussianBlur == enabled) return;
    _useGaussianBlur = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyUseGaussianBlur, enabled);
  }

  /// 设置模糊等级交叉淡入淡出开关并持久化。
  Future<void> setBlurLevelCrossfade(bool enabled) async {
    if (_blurLevelCrossfade == enabled) return;
    _blurLevelCrossfade = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyBlurLevelCrossfade, enabled);
  }

  /// 设置「提前换行」开关并持久化。
  Future<void> setEarlyLineSwitch(bool enabled) async {
    if (_earlyLineSwitch == enabled) return;
    _earlyLineSwitch = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyEarlyLineSwitch, enabled);
  }

  /// 设置模糊等级渐变时长并持久化（clamp 到 50~1000ms）。
  Future<void> setBlurLevelFadeMs(double value) async {
    final clamped =
        value.clamp(minBlurLevelFadeMs, maxBlurLevelFadeMs);
    if (clamped == _blurLevelFadeMs) return;
    _blurLevelFadeMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyBlurLevelFadeMs, _blurLevelFadeMs);
  }

  /// 设置当前行入场模糊褪去时长并持久化（clamp 到 100~1000ms）。
  Future<void> setEntryBlurFadeMs(double value) async {
    final clamped = value.clamp(minEntryBlurFadeMs, maxEntryBlurFadeMs);
    if (clamped == _entryBlurFadeMs) return;
    _entryBlurFadeMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyEntryBlurFadeMs, _entryBlurFadeMs);
  }

  /// 设置歌词模糊强度倍数并持久化。
  Future<void> setBlurIntensity(double value) async {
    final clamped = value.clamp(minBlurIntensityForCurrentPlatform,
        maxBlurIntensityForCurrentPlatform);
    if (clamped == _blurIntensity) return;
    _blurIntensity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyBlurIntensity, _blurIntensity);
  }

  /// 设置辉光效果开关并持久化。
  Future<void> setUseGlowEffect(bool enabled) async {
    if (_useGlowEffect == enabled) return;
    _useGlowEffect = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyUseGlowEffect, enabled);
  }

  /// 设置辉光强度倍数并持久化。
  Future<void> setGlowIntensity(double value) async {
    final clamped = value.clamp(
        minGlowIntensityForCurrentPlatform, maxGlowIntensityForCurrentPlatform);
    if (clamped == _glowIntensity) return;
    _glowIntensity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyGlowIntensity, _glowIntensity);
  }

  /// 设置辉光字符缩放开关并持久化。
  Future<void> setUseGlowCharScale(bool enabled) async {
    if (_glowCharScale == enabled) return;
    _glowCharScale = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyGlowCharScale, enabled);
  }

  /// 设置歌词字体柔边抗锯齿开关并持久化。
  Future<void> setSoftEdgeAntiAlias(bool enabled) async {
    if (_softEdgeAntiAlias == enabled) return;
    _softEdgeAntiAlias = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keySoftEdgeAntiAlias, enabled);
  }

  /// 设置动态流光背景开关并持久化。
  Future<void> setUseFlowingBackground(bool enabled) async {
    if (_useFlowingBackground == enabled) return;
    _useFlowingBackground = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyUseFlowingBackground, enabled);
  }

  /// 设置动态流光背景样式并持久化（默认 [FlowingBackgroundStyle.classic]）。
  Future<void> setFlowingBackgroundStyle(FlowingBackgroundStyle style) async {
    if (_flowingBackgroundStyle == style) return;
    _flowingBackgroundStyle = style;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _keyFlowingBackgroundStyle, flowingBackgroundStyleToName(style));
  }

  /// 设置梨形网格背景模糊强度倍率并持久化（越界/NaN 钳位或回退默认值）。
  Future<void> setPearMeshBlurScale(double scale) async {
    final clamped = clampPearMeshBlurScale(scale);
    if (_pearMeshBlurScale == clamped) return;
    _pearMeshBlurScale = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyPearMeshBlurScale, clamped);
  }

  /// 设置男女对唱歌词优化开关并持久化。
  Future<void> setUseDuetLayout(bool enabled) async {
    if (_useDuetLayout == enabled) return;
    _useDuetLayout = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyUseDuetLayout, enabled);
  }

  /// 设置歌词整体水平位置并持久化（对唱开启时不改写本值）。
  Future<void> setLyricPosition(LyricPosition position) async {
    if (_lyricPosition == position) return;
    _lyricPosition = position;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyLyricPosition, position.name);
  }

  /// 设置平衡行换行开关并持久化。
  Future<void> setLineBalance(bool enabled) async {
    if (_lineBalance == enabled) return;
    _lineBalance = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyLineBalance, enabled);
  }

  /// 设置中英文自动间距开关并持久化（P2-3）。
  Future<void> setAutoSpace(bool enabled) async {
    if (_autoSpace == enabled) return;
    _autoSpace = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAutoSpace, enabled);
  }

  /// 设置歌词省电模式开关并持久化。
  /// 开启后歌词界面锁定 60fps，用户上下滑动歌词时临时解锁帧率限制。
  Future<void> setEcoMode(bool enabled) async {
    if (_ecoMode == enabled) return;
    _ecoMode = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyEcoMode, enabled);
  }

  /// 设置歌词动态字体颜色开关并持久化。
  /// 开启后当前行歌词颜色按「(1 - 比例) 白 + 比例 封面提取色」混色（仅 AM 播放器生效）。
  Future<void> setUseDynamicLyricColor(bool enabled) async {
    if (_useDynamicLyricColor == enabled) return;
    _useDynamicLyricColor = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyUseDynamicLyricColor, enabled);
  }

  /// 设置动态颜色混色比例并持久化。
  ///
  /// 范围 [minDynamicColorMixRatio]~[maxDynamicColorMixRatio]，默认 0.15。
  /// 同值早退（不重复落盘 / 通知）；比例变化由已订阅 [LyricPreferences] 的
  /// 歌词视图重算当前行颜色，下一帧即生效。
  Future<void> setDynamicColorMixRatio(double ratio) async {
    final clamped = ratio.clamp(
        minDynamicColorMixRatioForCurrentPlatform,
        maxDynamicColorMixRatioForCurrentPlatform);
    if (clamped == _dynamicColorMixRatio) return;
    _dynamicColorMixRatio = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyDynamicColorMixRatio, _dynamicColorMixRatio);
  }

  /// 设置「上方行使用已播颜色」开关并持久化。
  ///
  /// 只影响当前行以上的行（清晰层与模糊层），当前行/下方行不变。
  Future<void> setUseAboveLinesPlayedColor(bool enabled) async {
    if (_useAboveLinesPlayedColor == enabled) return;
    _useAboveLinesPlayedColor = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAboveLinesPlayedColor, enabled);
  }

  /// 设置辉光触发阈值系数并持久化。
  ///
  /// 触发阈值 = 歌词字长中位数 × 该系数，范围 [minGlowThresholdFactor]~
  /// [maxGlowThresholdFactor]（默认 [defaultGlowThresholdFactor]=1.2）。
  /// 系数越小越容易触发辉光。
  Future<void> setGlowThresholdFactor(double value) async {
    final clamped = value.clamp(minGlowThresholdFactorForCurrentPlatform,
        maxGlowThresholdFactorForCurrentPlatform);
    if (clamped == _glowThresholdFactor) return;
    _glowThresholdFactor = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyGlowThresholdFactor, _glowThresholdFactor);
  }

  /// 设置辉光触发判定模式（自适应 / 固定时长）并持久化。
  ///
  /// 同值早退（不重复落盘 / 通知）；切换后由 AppleLyricsView 的
  /// LyricPreferences 监听触发阈值重算，下一帧即生效。
  Future<void> setGlowThresholdMode(GlowThresholdMode mode) async {
    if (_glowThresholdMode == mode) return;
    _glowThresholdMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyGlowThresholdMode, mode.name);
  }

  /// 设置辉光固定时长判定阈值（ms）并持久化。
  ///
  /// 范围 [minGlowFixedThresholdMsForCurrentPlatform]~
  /// [maxGlowFixedThresholdMsForCurrentPlatform]。仅 fixed 判定模式生效。
  Future<void> setGlowFixedThresholdMs(double value) async {
    final clamped = value.clamp(minGlowFixedThresholdMsForCurrentPlatform,
        maxGlowFixedThresholdMsForCurrentPlatform);
    if (clamped == _glowFixedThresholdMs) return;
    _glowFixedThresholdMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyGlowFixedThresholdMs, _glowFixedThresholdMs);
  }

  /// 设置非当前行缩放并持久化。
  ///
  /// 该值同时驱动清晰层非当前行的 canvas.scale 与 AM 歌词模糊层离屏渲染缩放，
  /// 因此调节后两层始终严格重合，改变的只是背景行相对当前行的后退程度。
  Future<void> setInactiveScale(double value) async {
    final clamped = value.clamp(
        minInactiveScaleForCurrentPlatform, maxInactiveScaleForCurrentPlatform);
    if (clamped == _inactiveScale) return;
    _inactiveScale = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyInactiveScale, _inactiveScale);
  }

  /// 设置当前行垂直锚位并持久化。
  ///
  /// 锚位变化由 posY 弹簧在下一次 `setCurrentLine` 时重新求 target 自然生效，
  /// 无需额外失效任何布局缓存（行高/行顶与锚位无关）。
  Future<void> setAlignPosition(double value) async {
    final clamped = value.clamp(
        minAlignPositionForCurrentPlatform, maxAlignPositionForCurrentPlatform);
    if (clamped == _alignPosition) return;
    _alignPosition = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyAlignPosition, _alignPosition);
  }

  /// 设置级联错峰最大延迟并持久化。
  Future<void> setCascadeMaxDelayMs(double value) async {
    final clamped = value.clamp(minCascadeMaxDelayMsForCurrentPlatform,
        maxCascadeMaxDelayMsForCurrentPlatform);
    if (clamped == _cascadeMaxDelayMs) return;
    _cascadeMaxDelayMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyCascadeMaxDelayMs, _cascadeMaxDelayMs);
  }

  /// 设置级联错峰步长并持久化。
  Future<void> setCascadeBaseStepMs(double value) async {
    final clamped = value.clamp(minCascadeBaseStepMsForCurrentPlatform,
        maxCascadeBaseStepMsForCurrentPlatform);
    if (clamped == _cascadeBaseStepMs) return;
    _cascadeBaseStepMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyCascadeBaseStepMs, _cascadeBaseStepMs);
  }

  /// 设置级联衰减分母（x in 1/x）并持久化。
  Future<void> setCascadeDecayX(double value) async {
    final clamped = value.clamp(
        minCascadeDecayXForCurrentPlatform, maxCascadeDecayXForCurrentPlatform);
    if (clamped == _cascadeDecayX) return;
    _cascadeDecayX = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyCascadeDecayX, _cascadeDecayX);
  }

  /// 设置预启动提前量微调（ms）并持久化。
  Future<void> setPreStartBiasMs(double value) async {
    final clamped = value.clamp(minPreStartBiasMs, maxPreStartBiasMs);
    if (clamped == _preStartBiasMs) return;
    _preStartBiasMs = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyPreStartBiasMs, _preStartBiasMs);
  }

  /// 设置已播字上浮高度（px）并持久化。
  Future<void> setLiftHeightPx(double value) async {
    final clamped = value.clamp(
        minLiftHeightPxForCurrentPlatform, maxLiftHeightPxForCurrentPlatform);
    if (clamped == _liftHeightPx) return;
    _liftHeightPx = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyLiftHeightPx, _liftHeightPx);
  }

  /// 设置已播歌词透明度并持久化。
  Future<void> setPlayedOpacity(double value) async {
    final clamped = value.clamp(
        minPlayedOpacityForCurrentPlatform, maxPlayedOpacityForCurrentPlatform);
    if (clamped == _playedOpacity) return;
    _playedOpacity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyPlayedOpacity, _playedOpacity);
  }

  /// 设置未播歌词透明度并持久化。
  Future<void> setUnplayedOpacity(double value) async {
    final clamped = value.clamp(minUnplayedOpacityForCurrentPlatform,
        maxUnplayedOpacityForCurrentPlatform);
    if (clamped == _unplayedOpacity) return;
    _unplayedOpacity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyUnplayedOpacity, _unplayedOpacity);
  }

  /// 设置是否启用按行距渐隐并持久化。
  Future<void> setUseLineDistanceOpacity(bool value) async {
    if (_useLineDistanceOpacity == value) return;
    _useLineDistanceOpacity = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyLineDistanceOpacity, value);
  }

  /// 设置距离衰减系数并持久化。
  Future<void> setLineDistanceOpacityStep(double value) async {
    final clamped =
        value.clamp(minLineDistanceOpacityStep, maxLineDistanceOpacityStep);
    if (clamped == _lineDistanceOpacityStep) return;
    _lineDistanceOpacityStep = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyLineDistanceOpacityStep, _lineDistanceOpacityStep);
  }

  /// 设置远端透明度下限并持久化。
  Future<void> setLineDistanceOpacityFloor(double value) async {
    final clamped =
        value.clamp(minLineDistanceOpacityFloor, maxLineDistanceOpacityFloor);
    if (clamped == _lineDistanceOpacityFloor) return;
    _lineDistanceOpacityFloor = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
        _keyLineDistanceOpacityFloor, _lineDistanceOpacityFloor);
  }

  /// 设置副行是否跟随主行亮度并持久化。
  Future<void> setAuxFollowsMain(bool value) async {
    if (_auxFollowsMain == value) return;
    _auxFollowsMain = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyAuxFollowsMain, value);
  }

  /// 设置副行已播亮度并持久化。
  Future<void> setAuxPlayedOpacity(double value) async {
    final clamped =
        value.clamp(minAuxPlayedOpacity, maxAuxPlayedOpacity);
    if (clamped == _auxPlayedOpacity) return;
    _auxPlayedOpacity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyAuxPlayedOpacity, _auxPlayedOpacity);
  }

  /// 设置副行未播亮度并持久化。
  Future<void> setAuxUnplayedOpacity(double value) async {
    final clamped =
        value.clamp(minAuxUnplayedOpacity, maxAuxUnplayedOpacity);
    if (clamped == _auxUnplayedOpacity) return;
    _auxUnplayedOpacity = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyAuxUnplayedOpacity, _auxUnplayedOpacity);
  }

  /// 设置「歌词异步移动」并持久化。
  Future<void> setLineStagger(bool enabled) async {
    if (_lineStagger == enabled) return;
    _lineStagger = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyLineStagger, enabled);
  }

  /// 设置级联错峰起点（从当前行开始）并持久化。
  Future<void> setStaggerFromCurrentLine(bool enabled) async {
    if (_staggerFromCurrentLine == enabled) return;
    _staggerFromCurrentLine = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyStaggerFromCurrentLine, enabled);
  }

  /// 设置字内渐变模型（classic / sweep）并持久化。
  ///
  /// 同值早退（不重复落盘 / 通知）；切换后由 AppleLyricsView 的
  /// LyricPreferences 监听触发重绘，下一帧即生效。
  Future<void> setFillMode(LyricFillMode mode) async {
    if (_fillMode == mode) return;
    _fillMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFillMode, mode.name);
  }

  /// 设置动态颜色赋色方式（整行赋色 / 渐变赋色）并持久化。
  ///
  /// 同值早退（不重复落盘 / 通知）；切换后由 AppleLyricsView 的
  /// LyricPreferences 监听触发重绘，下一帧即生效。
  Future<void> setFillStyle(LyricFillStyle style) async {
    if (_fillStyle == style) return;
    _fillStyle = style;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFillStyle, style.name);
  }

  /// 设置「渐变赋色」的取色混白比例并持久化。
  ///
  /// 范围 [minGradientFillRatio]~[maxGradientFillRatio]（0~1），同值早退；
  /// 比例变化由已订阅 LyricPreferences 的歌词视图下一帧生效。
  Future<void> setGradientFillRatio(double ratio) async {
    final clamped =
        ratio.clamp(minGradientFillRatio, maxGradientFillRatio);
    if (clamped == _gradientFillRatio) return;
    _gradientFillRatio = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(
      _keyGradientFillRatio,
      _gradientFillRatio,
    );
  }

  /// 设置歌词翻译副行显示开关并持久化。
  Future<void> setShowTranslation(bool enabled) async {
    if (_showTranslation == enabled) return;
    _showTranslation = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowTranslation, enabled);
  }

  /// 设置注音（Ruby / 振假名）总开关并持久化。
  ///
  /// 与 [setShowTranslation] 同款：只落值 + 通知，渲染侧由
  /// `LyricRubyLayout` 的唯一闸口消费。关闭后注音带高度归零、行高随之收紧，
  /// 视图侧会重算行高并作废模糊图（见 `_onPreferencesChanged`）。
  Future<void> setShowRuby(bool enabled) async {
    if (_showRuby == enabled) return;
    _showRuby = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowRuby, enabled);
  }

  /// 设置辅助行显示模式（翻译/罗马音）并持久化。
  Future<void> setDisplayMode(LyricDisplayMode mode) async {
    if (_displayMode == mode) return;
    _displayMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyDisplayMode, mode.name);
  }

  /// 按当前歌曲的副行数据能力解析「应当显示哪一种」。口径与播放页按钮一致：
  ///
  /// - 翻译、罗马音都有 → 翻译（默认）
  /// - 只有罗马音（粤语/纯音译歌常见）→ 罗马音
  /// - 只有翻译，或两者都没有 → 翻译
  LyricDisplayMode resolveDisplayMode({
    required bool hasTranslation,
    required bool hasRoma,
  }) {
    if (hasTranslation) return LyricDisplayMode.translation;
    if (hasRoma) return LyricDisplayMode.roma;
    return LyricDisplayMode.translation;
  }

  /// 切歌/歌词加载完成后，按当前歌曲能力自动校正 [displayMode]。
  ///
  /// 只校正「显示哪一种」，**不动** [showTranslation] 开关态：模式始终对齐
  /// 这首歌实际有的副行数据——只有音译就保持音译，两者都有才用默认翻译。
  /// 开关关着也不强行改成翻译，否则音译-only 的歌关闭后图标会指向不存在的
  /// 翻译；用户之后打开开关时直接按这个已校正的模式显示。
  Future<void> syncDisplayModeToCapability({
    required bool hasTranslation,
    required bool hasRoma,
  }) async {
    final target = resolveDisplayMode(
      hasTranslation: hasTranslation,
      hasRoma: hasRoma,
    );
    if (_displayMode == target) return;
    await setDisplayMode(target);
  }

  /// 设置副行范围并持久化。
  ///
  /// 两张播放页各自监听本类：AM 页把范围解析成逐行展开进度并平滑过渡，
  /// MD3 页按范围重算行高，因此这里只负责落值 + 通知，不做任何渲染逻辑。
  Future<void> setAuxScope(LyricAuxScope scope) async {
    if (_auxScope == scope) return;
    _auxScope = scope;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAuxScope, scope.name);
  }

  /// 设置副行动画模式并持久化。
  ///
  /// 只落值 + 通知；AM 视图监听后按模式重算副行过渡时长，并注入渲染器。
  Future<void> setAuxAnim(LyricAuxAnim anim) async {
    if (_auxAnim == anim) return;
    _auxAnim = anim;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyAuxAnim, anim.name);
  }

  /// 设置「屏蔽歌词作者信息」开关并持久化。
  ///
  /// 各显示面通过监听本类的 notifyListeners 即时重过滤，无需切歌。
  Future<void> setHideLyricCredits(bool enabled) async {
    if (_hideLyricCredits == enabled) return;
    _hideLyricCredits = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyHideLyricCredits, enabled);
  }

  /// 设置自定义过滤正则并持久化（空串 = 恢复内置默认模式）。
  ///
  /// 合法性由调用方（设置页）经 `LyricCreditFilter.isValidPattern` 校验；
  /// 即使存入非法正则，过滤器侧也会编译失败回退默认，不会崩溃或误滤。
  Future<void> setCreditPattern(String pattern) async {
    final trimmed = pattern.trim();
    if (_creditPattern == trimmed) return;
    _creditPattern = trimmed;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (trimmed.isEmpty) {
      await prefs.remove(_keyCreditPattern);
    } else {
      await prefs.setString(_keyCreditPattern, trimmed);
    }
  }

  // ============== 间奏点（节奏点）自定义 ==============

  /// 设置间奏点水平起点系数（× 字号）并持久化。
  ///
  /// 渲染侧在 `paint()` 即时读取本值，调整无需切歌即生效。
  Future<void> setInterludeDotsStartX(double value) async {
    final clamped = value.clamp(minInterludeDotsStartXForCurrentPlatform,
        maxInterludeDotsStartXForCurrentPlatform);
    if (clamped == _interludeDotsStartX) return;
    _interludeDotsStartX = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyInterludeDotsStartX, _interludeDotsStartX);
  }

  /// 设置单个间奏点半径系数（× 字号）并持久化。
  Future<void> setInterludeDotRadius(double value) async {
    final clamped = value.clamp(minInterludeDotRadiusForCurrentPlatform,
        maxInterludeDotRadiusForCurrentPlatform);
    if (clamped == _interludeDotRadius) return;
    _interludeDotRadius = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyInterludeDotRadius, _interludeDotRadius);
  }

  /// 设置间奏点间距系数（× 字号，圆心到圆心）并持久化。
  Future<void> setInterludeDotSpacing(double value) async {
    final clamped = value.clamp(minInterludeDotSpacingForCurrentPlatform,
        maxInterludeDotSpacingForCurrentPlatform);
    if (clamped == _interludeDotSpacing) return;
    _interludeDotSpacing = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyInterludeDotSpacing, _interludeDotSpacing);
  }

  // ============== 歌词动画参数导入/导出（JSON / 预设） ==============

  /// 数值型参数键（JSON key = 本类 getter 名）。
  static const List<String> _animationNumValueKeys = <String>[
    'inactiveScale',
    'alignPosition',
    'liftHeightPx',
    'interludeDotsStartX',
    'interludeDotRadius',
    'interludeDotSpacing',
    'cascadeMaxDelayMs',
    'cascadeBaseStepMs',
    'cascadeDecayX',
    'preStartBiasMs',
    'dynamicColorMixRatio',
    'blurIntensity',
    'glowIntensity',
    'glowThresholdFactor',
    'glowFixedThresholdMs',
    'playedOpacity',
    'unplayedOpacity',
  ];

  /// 枚举型参数键及合法取值（持久化/导出均用 name 字符串）。
  static const Map<String, Set<String>> _animationEnumValueKeys =
      <String, Set<String>>{
    'glowThresholdMode': <String>{'adaptive', 'fixed'},
    'fillMode': <String>{'classic', 'sweep'},
  };

  /// 歌词动画页可导入/导出的全部参数键。
  static const List<String> animationValueKeys = <String>[
    ..._animationNumValueKeys,
    'staggerFromCurrentLine',
    ...<String>['glowThresholdMode', 'fillMode'],
  ];

  /// 把任意 JSON 值过滤成仅含合法键 + 合法类型的参数表。
  ///
  /// - 数值键只接受 [num]（int/double），统一转 double
  /// - 布尔键只接受 [bool]
  /// - 枚举键只接受已知 name 字符串（adaptive/fixed、classic/sweep）
  /// - 未知键、类型不符、非法枚举值一律丢弃
  static Map<String, Object?> sanitizeAnimationValues(Object? raw) {
    if (raw is! Map) return <String, Object?>{};
    final result = <String, Object?>{};
    for (final key in _animationNumValueKeys) {
      final value = raw[key];
      if (value is num) result[key] = value.toDouble();
    }
    final stagger = raw['staggerFromCurrentLine'];
    if (stagger is bool) result['staggerFromCurrentLine'] = stagger;
    for (final entry in _animationEnumValueKeys.entries) {
      final value = raw[entry.key];
      if (value is String && entry.value.contains(value)) {
        result[entry.key] = value;
      }
    }
    return result;
  }

  /// 导出本页 20 项当前值（数值均为 double，枚举为 name 字符串）。
  Map<String, Object?> exportAnimationValues() => <String, Object?>{
        'inactiveScale': _inactiveScale,
        'alignPosition': _alignPosition,
        'liftHeightPx': _liftHeightPx,
        'interludeDotsStartX': _interludeDotsStartX,
        'interludeDotRadius': _interludeDotRadius,
        'interludeDotSpacing': _interludeDotSpacing,
        'cascadeMaxDelayMs': _cascadeMaxDelayMs,
        'cascadeBaseStepMs': _cascadeBaseStepMs,
        'cascadeDecayX': _cascadeDecayX,
        'staggerFromCurrentLine': _staggerFromCurrentLine,
        'preStartBiasMs': _preStartBiasMs,
        'dynamicColorMixRatio': _dynamicColorMixRatio,
        'blurIntensity': _blurIntensity,
        'glowIntensity': _glowIntensity,
        'glowThresholdMode': _glowThresholdMode.name,
        'glowThresholdFactor': _glowThresholdFactor,
        'glowFixedThresholdMs': _glowFixedThresholdMs,
        'fillMode': _fillMode.name,
        'playedOpacity': _playedOpacity,
        'unplayedOpacity': _unplayedOpacity,
      };

  /// 应用本页参数。
  ///
  /// - 只处理 [sanitizeAnimationValues] 保留下来的键；缺失键保持当前值不变
  ///   （支持局部导入 / 前后版本兼容）
  /// - 逐项调用现有 setter，自动复用 setter 内部的 clamp 与持久化逻辑
  Future<void> applyAnimationValues(Map<String, Object?> rawValues) async {
    final values = sanitizeAnimationValues(rawValues);
    if (values.isEmpty) return;

    final inactiveScale = values['inactiveScale'];
    if (inactiveScale is double) await setInactiveScale(inactiveScale);
    final alignPosition = values['alignPosition'];
    if (alignPosition is double) await setAlignPosition(alignPosition);
    final liftHeightPx = values['liftHeightPx'];
    if (liftHeightPx is double) await setLiftHeightPx(liftHeightPx);
    final interludeDotsStartX = values['interludeDotsStartX'];
    if (interludeDotsStartX is double) {
      await setInterludeDotsStartX(interludeDotsStartX);
    }
    final interludeDotRadius = values['interludeDotRadius'];
    if (interludeDotRadius is double) {
      await setInterludeDotRadius(interludeDotRadius);
    }
    final interludeDotSpacing = values['interludeDotSpacing'];
    if (interludeDotSpacing is double) {
      await setInterludeDotSpacing(interludeDotSpacing);
    }
    final cascadeMaxDelayMs = values['cascadeMaxDelayMs'];
    if (cascadeMaxDelayMs is double) {
      await setCascadeMaxDelayMs(cascadeMaxDelayMs);
    }
    final cascadeBaseStepMs = values['cascadeBaseStepMs'];
    if (cascadeBaseStepMs is double) {
      await setCascadeBaseStepMs(cascadeBaseStepMs);
    }
    final cascadeDecayX = values['cascadeDecayX'];
    if (cascadeDecayX is double) await setCascadeDecayX(cascadeDecayX);
    final staggerFromCurrentLine = values['staggerFromCurrentLine'];
    if (staggerFromCurrentLine is bool) {
      await setStaggerFromCurrentLine(staggerFromCurrentLine);
    }
    final preStartBiasMs = values['preStartBiasMs'];
    if (preStartBiasMs is double) await setPreStartBiasMs(preStartBiasMs);
    final dynamicColorMixRatio = values['dynamicColorMixRatio'];
    if (dynamicColorMixRatio is double) {
      await setDynamicColorMixRatio(dynamicColorMixRatio);
    }
    final blurIntensity = values['blurIntensity'];
    if (blurIntensity is double) await setBlurIntensity(blurIntensity);
    final glowIntensity = values['glowIntensity'];
    if (glowIntensity is double) await setGlowIntensity(glowIntensity);
    final glowThresholdMode = values['glowThresholdMode'];
    if (glowThresholdMode is String) {
      await setGlowThresholdMode(
        glowThresholdMode == 'adaptive'
            ? GlowThresholdMode.adaptive
            : GlowThresholdMode.fixed,
      );
    }
    final glowThresholdFactor = values['glowThresholdFactor'];
    if (glowThresholdFactor is double) {
      await setGlowThresholdFactor(glowThresholdFactor);
    }
    final glowFixedThresholdMs = values['glowFixedThresholdMs'];
    if (glowFixedThresholdMs is double) {
      await setGlowFixedThresholdMs(glowFixedThresholdMs);
    }
    final fillMode = values['fillMode'];
    if (fillMode is String) {
      await setFillMode(
        fillMode == 'classic' ? LyricFillMode.classic : LyricFillMode.sweep,
      );
    }
    final playedOpacity = values['playedOpacity'];
    if (playedOpacity is double) await setPlayedOpacity(playedOpacity);
    final unplayedOpacity = values['unplayedOpacity'];
    if (unplayedOpacity is double) await setUnplayedOpacity(unplayedOpacity);
  }

  // ============== 歌词字体来源 ==============

  /// 设置字体来源并持久化。
  Future<void> setFontSource(LyricFontSource source) async {
    if (_fontSource == source) return;
    _fontSource = source;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFontSource, source.name);
  }

  /// 设置自定义字体文件路径并立即尝试加载注册。
  /// 传 null 清除路径并卸载已加载的字体（实际效果降级到 system）。
  Future<void> setCustomFontPath(String? path) async {
    if (_customFontPath == path) return;
    _customFontPath = path;
    final prefs = await SharedPreferences.getInstance();
    if (path != null) {
      await prefs.setString(_keyCustomFontPath, path);
      await _tryLoadCustomFont();
    } else {
      await prefs.remove(_keyCustomFontPath);
      _loadedCustomFontFamily = null;
      notifyListeners();
    }
  }

  Future<void> setCustomTextColor(ui.Color? color) async {
    if (_customTextColor?.toARGB32() == color?.toARGB32()) return;
    _customTextColor = color;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (color == null) {
      await prefs.remove(_keyCustomTextColor);
    } else {
      await prefs.setInt(_keyCustomTextColor, color.toARGB32());
    }
  }

  /// 内部：尝试用 FontLoader 加载 [_customFontPath] 指向的字体文件。
  /// 加载成功则填充 [_loadedCustomFontFamily] 并 notifyListeners。
  ///
  /// 注意：Flutter 的 FontLoader 不支持对同一 family name 重复调用 load()，
  /// 否则会抛异常。因此每次加载使用带计数器的唯一 family name。
  int _fontLoadCounter = 0;
  Future<void> _tryLoadCustomFont() async {
    final path = _customFontPath;
    if (path == null || path.isEmpty) {
      _loadedCustomFontFamily = null;
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      print('[LyricPreferences] 字体文件不存在: $path');
      _loadedCustomFontFamily = null;
      return;
    }
    try {
      final bytes = await file.readAsBytes();
      // 每次使用唯一的 family name，避免 FontLoader 重复注册同一 family 抛异常
      _fontLoadCounter++;
      final familyName = '$lyricCustomFontFamily#$_fontLoadCounter';
      final loader = FontLoader(familyName);
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedCustomFontFamily = familyName;
      notifyListeners();
    } catch (e) {
      print('[LyricPreferences] 字体加载失败: $e');
      _loadedCustomFontFamily = null;
      notifyListeners();
    }
  }

  /// 历史值 'bundled'（内置 SimHei 已移除）迁移为 [LyricFontSource.system]。
  static LyricFontSource _fontSourceFromName(String? name) {
    switch (name) {
      case 'custom':
        return LyricFontSource.custom;
      default:
        // 'bundled' 与未知值一并归入 system（bundled 字体已不再打包）
        return LyricFontSource.system;
    }
  }

  static LyricDisplayMode _displayModeFromName(String? name) {
    return name == 'roma' ? LyricDisplayMode.roma : LyricDisplayMode.translation;
  }

  /// 仅 'classic' → [LyricFillMode.classic]，其余（含 null / 未知值）→ sweep（默认）。
  static LyricFillMode _fillModeFromName(String? name) {
    return name == 'classic' ? LyricFillMode.classic : LyricFillMode.sweep;
  }

  /// 仅精确串命中：'wordGradient' / 'backgroundBloom'；
  /// 其余（含 null / 未知值）→ lineUniform（默认）。
  static LyricFillStyle _fillStyleFromName(String? name) {
    switch (name) {
      case 'wordGradient':
        return LyricFillStyle.wordGradient;
      case 'backgroundBloom':
        return LyricFillStyle.backgroundBloom;
      default:
        return LyricFillStyle.lineUniform;
    }
  }

  /// 仅 'adaptive' → [GlowThresholdMode.adaptive]，其余（含 null / 未知值）→ fixed（默认）。
  static GlowThresholdMode _glowThresholdModeFromName(String? name) {
    return name == 'adaptive'
        ? GlowThresholdMode.adaptive
        : GlowThresholdMode.fixed;
  }

  /// 重置为默认值（按设备类型：手机 / Pad 差异化默认）。
  Future<void> reset() async {
    _fontSize = defaultFontSizeForCurrentPlatform;
    _textSizeOffset = defaultTextSizeOffset;
    _lineSpacing = defaultLineSpacingForCurrentPlatform;
    _fontWeight = defaultFontWeightForCurrentPlatform;
    _useGaussianBlur = false;
    _blurIntensity = defaultBlurIntensity;
    _blurLevelCrossfade = false;
    _blurLevelFadeMs = defaultBlurLevelFadeMs;
    _earlyLineSwitch = false;
    _entryBlurFadeMs = defaultEntryBlurFadeMs;
    _useGlowEffect = false;
    _useFlowingBackground = false;
    _flowingBackgroundStyle = FlowingBackgroundStyle.classic;
    _pearMeshBlurScale = kPearMeshDefaultBlurScale;
    _useDuetLayout = false;
    _lyricPosition = LyricPosition.left;
    _lineBalance = false;
    _showTranslation = true;
    _showRuby = defaultShowRuby;
    _displayMode = LyricDisplayMode.translation;
    _fontSource = LyricFontSource.system;
    _customFontPath = null;
    _customTextColor = null;
    _loadedCustomFontFamily = null;
    _ecoMode = false;
    _useDynamicLyricColor = false;
    _dynamicColorMixRatio = defaultDynamicColorMixRatioForCurrentPlatform;
    _useAboveLinesPlayedColor = defaultUseAboveLinesPlayedColor;
    _glowThresholdFactor = defaultGlowThresholdFactorForCurrentPlatform;
    _glowThresholdMode = GlowThresholdMode.fixed;
    _glowFixedThresholdMs = defaultGlowFixedThresholdMsForCurrentPlatform;
    _glowIntensity = defaultGlowIntensityForCurrentPlatform;
    _glowCharScale = defaultGlowCharScale;
    _softEdgeAntiAlias = defaultSoftEdgeAntiAlias;
    _inactiveScale = defaultInactiveScaleForCurrentPlatform;
    _alignPosition = defaultAlignPositionForCurrentPlatform;
    _cascadeMaxDelayMs = defaultCascadeMaxDelayMsForCurrentPlatform;
    _cascadeBaseStepMs = defaultCascadeBaseStepMsForCurrentPlatform;
    _cascadeDecayX = defaultCascadeDecayXForCurrentPlatform;
    _preStartBiasMs = defaultPreStartBiasMs;
    _liftHeightPx = defaultLiftHeightPxForCurrentPlatform;
    _staggerFromCurrentLine = defaultStaggerFromCurrentLine;
    _lineStagger = defaultLineStagger;
    _fillMode = LyricFillMode.sweep;
    _fillStyle = LyricFillStyle.lineUniform;
    _gradientFillRatio = defaultGradientFillRatio;
    _hideLyricCredits = false;
    _creditPattern = '';
    _interludeDotsStartX = defaultInterludeDotsStartXForCurrentPlatform;
    _interludeDotRadius = defaultInterludeDotRadiusForCurrentPlatform;
    _interludeDotSpacing = defaultInterludeDotSpacingForCurrentPlatform;
    _playedOpacity = defaultPlayedOpacityForCurrentPlatform;
    _unplayedOpacity = defaultUnplayedOpacityForCurrentPlatform;
    _useLineDistanceOpacity = defaultUseLineDistanceOpacity;
    _lineDistanceOpacityStep = defaultLineDistanceOpacityStep;
    _lineDistanceOpacityFloor = defaultLineDistanceOpacityFloor;
    _auxFollowsMain = defaultAuxFollowsMain;
    _auxPlayedOpacity = defaultAuxPlayedOpacity;
    _auxUnplayedOpacity = defaultAuxUnplayedOpacity;
    _auxScope = LyricAuxScope.currentLine;
    _auxAnim = LyricAuxAnim.flip;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyFontSize, _fontSize);
    await prefs.setDouble(_keyTextSizeOffset, _textSizeOffset);
    await prefs.setDouble(_keyLineSpacing, _lineSpacing);
    await prefs.setInt(_keyFontWeight, _fontWeight);
    await prefs.setBool(_keyUseGaussianBlur, _useGaussianBlur);
    await prefs.remove(_keyBlurIntensity);
    await prefs.remove(_keyBlurLevelCrossfade);
    await prefs.remove(_keyBlurLevelFadeMs);
    await prefs.remove(_keyEarlyLineSwitch);
    await prefs.setBool(_keyUseGlowEffect, _useGlowEffect);
    await prefs.setBool(_keyUseFlowingBackground, _useFlowingBackground);
    await prefs.remove(_keyFlowingBackgroundStyle);
    await prefs.remove(_keyPearMeshBlurScale);
    await prefs.setBool(_keyUseDuetLayout, _useDuetLayout);
    await prefs.remove(_keyLyricPosition);
    await prefs.setBool(_keyLineBalance, _lineBalance);
    await prefs.setBool(_keyShowTranslation, _showTranslation);
    await prefs.setBool(_keyShowRuby, _showRuby);
    await prefs.setString(_keyDisplayMode, _displayMode.name);
    await prefs.remove(_keyEcoMode);
    await prefs.remove(_keyUseDynamicLyricColor);
    await prefs.remove(_keyDynamicColorMixRatio);
    await prefs.remove(_keyAboveLinesPlayedColor);
    await prefs.remove(_keyGlowThresholdFactor);
    await prefs.remove(_keyGlowThresholdMode);
    await prefs.remove(_keyGlowFixedThresholdMs);
    await prefs.remove(_keyGlowIntensity);
    await prefs.remove(_keyGlowCharScale);
    await prefs.remove(_keySoftEdgeAntiAlias);
    await prefs.remove(_keyInactiveScale);
    await prefs.remove(_keyAlignPosition);
    await prefs.remove(_keyCascadeMaxDelayMs);
    await prefs.remove(_keyCascadeBaseStepMs);
    await prefs.remove(_keyCascadeDecayX);
    await prefs.remove(_keyPreStartBiasMs);
    await prefs.remove(_keyLiftHeightPx);
    await prefs.remove(_keyStaggerFromCurrentLine);
    await prefs.remove(_keyLineStagger);
    await prefs.remove(_keyFillMode);
    await prefs.remove(_keyFillStyle);
    await prefs.remove(_keyGradientFillRatio);
    await prefs.remove(_keyHideLyricCredits);
    await prefs.remove(_keyCreditPattern);
    await prefs.remove(_keyInterludeDotsStartX);
    await prefs.remove(_keyInterludeDotRadius);
    await prefs.remove(_keyInterludeDotSpacing);
    await prefs.remove(_keyPlayedOpacity);
    await prefs.remove(_keyUnplayedOpacity);
    await prefs.remove(_keyLineDistanceOpacity);
    await prefs.remove(_keyLineDistanceOpacityStep);
    await prefs.remove(_keyLineDistanceOpacityFloor);
    await prefs.remove(_keyAuxFollowsMain);
    await prefs.remove(_keyAuxPlayedOpacity);
    await prefs.remove(_keyAuxUnplayedOpacity);
    await prefs.remove(_keyAuxScope);
    await prefs.remove(_keyAuxAnim);
    await prefs.remove(_keyFontSource);
    await prefs.remove(_keyCustomFontPath);
    await prefs.remove(_keyCustomTextColor);
  }
}
