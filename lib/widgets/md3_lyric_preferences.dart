import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/services/windows_default_font.dart';
import 'apple_lyrics/layout/lyric_layout.dart';
import 'apple_lyrics/layout/lyric_preferences.dart'
    show LyricPosition, lyricPositionFromName;

/// MD3 风格播放页歌词字体来源枚举。
///
/// 与 Apple Music 风格播放页的 [LyricFontSource] 解耦，持久化到独立的
/// SharedPreferences key，允许两种播放页独立设置歌词字体。
///
/// `bundled` 已废弃（内置 SimHei 已移除），仅保留枚举值以稳定
/// `fontSource.index` 的原生契约（0=system 1=bundled 2=custom），行为等同 system。
enum Md3LyricFontSource { system, bundled, custom }

/// MD3 歌词副行显示模式：翻译或罗马音。
enum Md3LyricDisplayMode { translation, roma }

/// MD3 风格播放页的歌词显示偏好（字号 + 行间距 + 字体）。
///
/// 与 `LyricPreferences`（Apple Music 风格播放页）完全独立的另一份配置：
/// - 独立的 SharedPreferences key 前缀（`md3_lyric_*`）
/// - 独立的 static instance
/// - 独立的字段默认值
///
/// 这样两种播放页的歌词设置互不影响，用户在一种播放页中修改
/// 字号/行间距/字体不会污染另一种播放页。
class Md3LyricPreferences extends ChangeNotifier {
  Md3LyricPreferences._();
  static final Md3LyricPreferences instance = Md3LyricPreferences._();

  /// MD3 歌词自定义字体注册到 Flutter 的 family 名（固定前缀）。
  ///
  /// 与 [CustomFontLoader.customFontFamily] / [LyricPreferences.lyricCustomFontFamily]
  /// 都不同，避免家族名冲突。
  static const String md3LyricCustomFontFamily = 'Md3LyricUserCustomFont';

  // ============== 范围与默认值 ==============

  /// 字号最小值（px）
  static const double minFontSize = 12;

  /// 字号最大值（px）
  static const double maxFontSize = 50;

  /// 字号默认值（px）— 未持久化时新用户使用的字号。
  static const double defaultUserFontSize = 22;

  /// 行间距系数最小值
  static const double minLineSpacing = 0.8;

  /// 行间距系数最大值
  static const double maxLineSpacing = 2.4;

  /// 行间距系数默认值
  static const double defaultLineSpacing = 2.0;

  /// 字重最小值（FontWeight.value，细体）
  static const int minFontWeight = 300;

  /// 字重最大值（FontWeight.value，黑体）
  static const int maxFontWeight = 900;

  /// 字重默认值（FontWeight.value，常规）
  ///
  /// 作为当前行字重；非当前行自动细两档（下限 [minFontWeight]）。
  static const int defaultFontWeight = 600;

  // ============== SharedPreferences keys（独立于 Apple Music 版本） ==============

  static const String _keyFontSize = 'md3_lyric_font_size';
  static const String _keyLineSpacing = 'md3_lyric_line_spacing';
  static const String _keyFontWeight = 'md3_lyric_font_weight';
  static const String _keyFontSource = 'md3_lyric_font_source';
  static const String _keyCustomFontPath = 'md3_lyric_custom_font_path';
  static const String _keyCustomTextColor = 'md3_lyric_custom_text_color';
  static const String _keyShowAuxiliary = 'md3_lyric_show_auxiliary';
  static const String _keyDisplayMode = 'md3_lyric_display_mode';
  static const String _keyPosition = 'md3_lyric_position';

  /// 歌词水平位置默认值：居中（MD3 播放页的历史样式；AM 默认置左）。
  static const LyricPosition defaultPosition = LyricPosition.center;

  // ============== 当前值 ==============

  double _fontSize = defaultUserFontSize;
  double _lineSpacing = defaultLineSpacing;
  int _fontWeight = defaultFontWeight;
  Md3LyricFontSource _fontSource = Md3LyricFontSource.system;
  bool _showAuxiliary = true;
  Md3LyricDisplayMode _displayMode = Md3LyricDisplayMode.translation;
  LyricPosition _position = defaultPosition;
  String? _customFontPath;
  Color? _customTextColor;
  // 运行时加载成功后填充的 family（仅 custom 模式且加载成功时非 null）
  String? _loadedCustomFontFamily;
  bool _loaded = false;

  /// 生效字号：按本文件实际施加的当前行字重（[fontWeight]）钳可读下限（细体 <w400 → 13px）。
  double get fontSize => LyricLayout.clampReadableFontSize(
    _fontSize,
    fontWeightValue: _fontWeight,
  );
  double get lineSpacing => _lineSpacing;

  /// 当前行字重（FontWeight.value 数值，范围 [minFontWeight]~[maxFontWeight]）。
  int get fontWeightValue => _fontWeight;

  /// 当前行字重对应 [FontWeight]（供 TextStyle 使用）。
  FontWeight get fontWeight => FontWeight(_fontWeight);

  /// 非当前行字重：当前行字重细两档（下限 [minFontWeight]），保留主次对比。
  FontWeight get otherFontWeight =>
      FontWeight((_fontWeight - 200).clamp(minFontWeight, maxFontWeight));
  Md3LyricFontSource get fontSource => _fontSource;
  bool get showAuxiliary => _showAuxiliary;

  Md3LyricDisplayMode get displayMode => _displayMode;

  /// 歌词整体水平位置。与 AM 分开保存：两套播放页的默认值不同。
  ///
  /// 「男女对唱歌词优化」开启时逐行对齐接管，本值保留但不生效（同 AM）。
  LyricPosition get position => _position;
  String? get customFontPath => _customFontPath;
  Color? get customTextColor => _customTextColor;

  /// 自定义字体（[Md3LyricFontSource.custom]）是否加载成功。
  ///
  /// 面板提示「已应用自定义字体 / 字体加载失败」必须用它：
  /// [effectiveFontFamily] 在 Windows 的 system 档也非 null（内置 KuPodMusicDiskSans 字体），
  /// 用它判断会把「回落到默认字体」误报成「自定义字体已生效」。
  bool get customFontLoaded => _loadedCustomFontFamily != null;

  /// 当前生效的 fontFamily（传给 TextPainter 的 TextStyle）：
  /// - [Md3LyricFontSource.system]：Windows 返回内置 KuPodMusicDiskSans 字体（与全局 UI 同族，
  ///   否则「还原所有设置」后歌词会掉到引擎兜底字形）；其他平台返回 null，
  ///   让 Flutter 走系统字体链
  /// - [Md3LyricFontSource.bundled]：已废弃（内置 SimHei 已移除），等同 system
  /// - [Md3LyricFontSource.custom]：返回 [_loadedCustomFontFamily]，
  ///   加载失败时降级为对应平台默认字体（Windows = 内置 KuPodMusicDiskSans 字体）
  String? get effectiveFontFamily {
    switch (_fontSource) {
      case Md3LyricFontSource.system:
      case Md3LyricFontSource.bundled:
        return WindowsDefaultFont.loadedFamily;
      case Md3LyricFontSource.custom:
        return _loadedCustomFontFamily ?? WindowsDefaultFont.loadedFamily;
    }
  }

  /// 实际行高系数，供 LyricsView 计算 line height。
  /// 与 Apple Music 的公式一致：fontSize 直接作为行高像素基准，
  /// lineSpacing 作为倍数。
  double get lineHeightMultiplier => _lineSpacing;

  /// 从 SharedPreferences 加载。App 启动时调用一次。
  Future<void> load() async {
    if (_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    _fontSize = prefs.getDouble(_keyFontSize) ?? defaultUserFontSize;
    _lineSpacing = prefs.getDouble(_keyLineSpacing) ?? defaultLineSpacing;
    _fontWeight =
        (prefs.getInt(_keyFontWeight) ?? defaultFontWeight)
            .clamp(minFontWeight, maxFontWeight);
    _fontSource = _fontSourceFromName(prefs.getString(_keyFontSource));
    _showAuxiliary = prefs.getBool(_keyShowAuxiliary) ?? true;
    _displayMode = _displayModeFromName(prefs.getString(_keyDisplayMode));
    final String? positionName = prefs.getString(_keyPosition);
    _position = positionName == null
        ? defaultPosition
        : lyricPositionFromName(positionName);
    _customFontPath = prefs.getString(_keyCustomFontPath);
    final colorValue = prefs.getInt(_keyCustomTextColor);
    _customTextColor = colorValue == null ? null : Color(colorValue);
    _loaded = true;
    notifyListeners();
    // 若已配置自定义字体，立即尝试加载
    if (_fontSource == Md3LyricFontSource.custom) {
      await _tryLoadCustomFont();
    }
  }

  /// 设置字号并持久化。
  Future<void> setFontSize(double size) async {
    final clamped = size.clamp(minFontSize, maxFontSize);
    if (clamped == _fontSize) return;
    _fontSize = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyFontSize, _fontSize);
  }

  /// 设置行间距系数并持久化。
  Future<void> setLineSpacing(double spacing) async {
    final clamped = spacing.clamp(minLineSpacing, maxLineSpacing);
    if (clamped == _lineSpacing) return;
    _lineSpacing = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyLineSpacing, _lineSpacing);
  }

  /// 设置字重并持久化。会触发 [notifyListeners]。
  Future<void> setFontWeight(int value) async {
    final clamped = value.clamp(minFontWeight, maxFontWeight);
    if (clamped == _fontWeight) return;
    _fontWeight = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyFontWeight, _fontWeight);
  }

  /// 设置字体来源并持久化。
  Future<void> setFontSource(Md3LyricFontSource source) async {
    if (_fontSource == source) return;
    _fontSource = source;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyFontSource, source.name);
  }

  /// 设置副歌词显示开关并持久化。
  Future<void> setShowAuxiliary(bool enabled) async {
    if (_showAuxiliary == enabled) return;
    _showAuxiliary = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyShowAuxiliary, enabled);
  }

  /// 设置副歌词模式并持久化。
  Future<void> setDisplayMode(Md3LyricDisplayMode mode) async {
    if (_displayMode == mode) return;
    _displayMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyDisplayMode, mode.name);
  }

  /// 设置歌词整体水平位置并持久化。
  Future<void> setPosition(LyricPosition position) async {
    if (_position == position) return;
    _position = position;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyPosition, position.name);
  }

  /// 按当前歌曲的副歌词数据能力解析「应当显示哪一种」。口径与 AM 播放页一致：
  ///
  /// - 翻译、罗马音都有 → 翻译（默认）
  /// - 只有罗马音（粤语/纯音译歌常见）→ 罗马音
  /// - 只有翻译，或两者都没有 → 翻译
  Md3LyricDisplayMode resolveDisplayMode({
    required bool hasTranslation,
    required bool hasRoma,
  }) {
    if (hasTranslation) return Md3LyricDisplayMode.translation;
    if (hasRoma) return Md3LyricDisplayMode.roma;
    return Md3LyricDisplayMode.translation;
  }

  /// 切歌/歌词加载完成后，按当前歌曲能力自动校正 [displayMode]。
  ///
  /// 只校正「显示哪一种」，**不动** [showAuxiliary] 开关态：模式始终对齐这
  /// 首歌实际有的副行数据——只有音译就保持音译，两者都有才用默认翻译；
  /// 开关关着也不强行改成翻译，避免音译-only 的歌关闭后图标指向不存在的翻译。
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

  /// 设置自定义字体文件路径并立即尝试加载注册。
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

  Future<void> setCustomTextColor(Color? color) async {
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

  /// 重置为默认值（不影响 Apple Music 风格的设置）。
  Future<void> reset() async {
    _fontSize = defaultUserFontSize;
    _lineSpacing = defaultLineSpacing;
    _fontWeight = defaultFontWeight;
    _fontSource = Md3LyricFontSource.system;
    _showAuxiliary = true;
    _displayMode = Md3LyricDisplayMode.translation;
    _position = defaultPosition;
    _customFontPath = null;
    _customTextColor = null;
    _loadedCustomFontFamily = null;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_keyFontSize, _fontSize);
    await prefs.setDouble(_keyLineSpacing, _lineSpacing);
    await prefs.remove(_keyFontWeight);
    await prefs.remove(_keyFontSource);
    await prefs.remove(_keyShowAuxiliary);
    await prefs.remove(_keyDisplayMode);
    await prefs.remove(_keyPosition);
    await prefs.remove(_keyCustomFontPath);
    await prefs.remove(_keyCustomTextColor);
  }

  /// 内部：尝试用 FontLoader 加载 [_customFontPath] 指向的字体文件。
  ///
  /// 注意：Flutter 的 FontLoader 不支持对同一 family name 重复调用 load()，
  /// 因此每次加载使用带计数器的唯一 family name。
  int _fontLoadCounter = 0;
  Future<void> _tryLoadCustomFont() async {
    final path = _customFontPath;
    if (path == null || path.isEmpty) {
      _loadedCustomFontFamily = null;
      return;
    }
    final file = File(path);
    if (!file.existsSync()) {
      print('[Md3LyricPreferences] 字体文件不存在: $path');
      _loadedCustomFontFamily = null;
      return;
    }
    try {
      final bytes = await file.readAsBytes();
      _fontLoadCounter++;
      final familyName = '$md3LyricCustomFontFamily#$_fontLoadCounter';
      final loader = FontLoader(familyName);
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _loadedCustomFontFamily = familyName;
      notifyListeners();
    } catch (e) {
      print('[Md3LyricPreferences] 字体加载失败: $e');
      _loadedCustomFontFamily = null;
      notifyListeners();
    }
  }

  /// 历史值 'bundled'（内置 SimHei 已移除）迁移为 [Md3LyricFontSource.system]。
  static Md3LyricFontSource _fontSourceFromName(String? name) {
    switch (name) {
      case 'custom':
        return Md3LyricFontSource.custom;
      default:
        // 'bundled' 与未知值一并归入 system（bundled 字体已不再打包）
        return Md3LyricFontSource.system;
    }
  }

  static Md3LyricDisplayMode _displayModeFromName(String? name) {
    return name == Md3LyricDisplayMode.roma.name
        ? Md3LyricDisplayMode.roma
        : Md3LyricDisplayMode.translation;
  }
}
