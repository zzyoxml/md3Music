import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme_builder.dart';
import '../../core/utils/artwork_color_extractor.dart';
import '../../providers/player_provider.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/apple_lyrics/layout/lyric_preferences.dart';
import '../../widgets/theme_transition_scope.dart';

/// 当前歌曲的封面主色，供播放页与各个迷你播放器共用（一首歌只取一次色）。
class PlayerCoverSeed extends ChangeNotifier {
  PlayerCoverSeed._();

  static final PlayerCoverSeed instance = PlayerCoverSeed._();

  /// 测试注入点：替换取色。
  @visibleForTesting
  static Future<Color?> Function(String? url)? debugExtract;

  String? _url;
  Color? _color;

  /// null = 尚未取到或封面不可用。取色期间保留上一首的颜色，避免先闪回主题色。
  Color? get color => _color;

  Future<void> request(String? url) async {
    if (url == _url) return;
    _url = url;
    final Color? color = await (debugExtract ?? ArtworkColorExtractor.extract)(
      url,
    );
    // 期间已切到别的歌：丢弃过期结果
    if (_url != url) return;
    // 失败不记住，下次还能重试
    if (color == null) _url = null;
    if (color == _color) return;
    _color = color;
    notifyListeners();
  }

  @visibleForTesting
  void debugReset() {
    _url = null;
    _color = null;
  }
}

/// 播放界面的封面取色主题：[child] 内的主题色改由当前封面生成，否则原样沿用
/// 外层主题。MD3 播放页在开启「歌词动态颜色」或「动态流光背景」时启用；迷你
/// 播放条的进度条（[PlayerCoverTheme.miniProgress]）在 AM 样式下也启用。
///
/// 同时提供 [ThemeTransitionScope]，让流光背景与歌词颜色跟主题同步过渡。
class PlayerCoverTheme extends StatefulWidget {
  const PlayerCoverTheme({super.key, required this.child})
    : _enabledInAmStyle = false;

  const PlayerCoverTheme.miniProgress({super.key, required this.child})
    : _enabledInAmStyle = true;

  final Widget child;
  final bool _enabledInAmStyle;

  @override
  State<PlayerCoverTheme> createState() => _PlayerCoverThemeState();
}

class _PlayerCoverThemeState extends State<PlayerCoverTheme> {
  /// 各处共用的主题缓存（最近几份）：由种子色生成整套主题不便宜。
  static final Map<Object, ThemeData> _themes = <Object, ThemeData>{};

  String? _url;
  bool _retryScheduled = false;

  @override
  void initState() {
    super.initState();
    LyricPreferences.instance.addListener(_onPrefsChanged);
    PlayerCoverSeed.instance.addListener(_rebuild);
  }

  @override
  void dispose() {
    LyricPreferences.instance.removeListener(_onPrefsChanged);
    PlayerCoverSeed.instance.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  static bool get _coverColorsWanted {
    final LyricPreferences prefs = LyricPreferences.instance;
    return prefs.useDynamicLyricColor || prefs.useFlowingBackground;
  }

  bool _wasWanted = _coverColorsWanted;

  void _onPrefsChanged() {
    final bool wanted = _coverColorsWanted;
    if (wanted == _wasWanted) return;
    _wasWanted = wanted;
    _url = null;
    _rebuild();
  }

  void _requestSeed(String? url) {
    if (url == null || url == _url || _retryScheduled) return;
    _retryScheduled = true;
    // build 期间不能触发其它监听者重建
    scheduleMicrotask(() {
      _retryScheduled = false;
      if (!mounted) return;
      _url = url;
      unawaited(PlayerCoverSeed.instance.request(url));
    });
  }

  ThemeData _themeFor(ThemeProvider provider, Brightness brightness, Color seed) {
    final Object key = (
      seed,
      brightness,
      provider.useOledBlack,
      provider.effectiveFontFamily,
      provider.customTextColor,
      provider.emphasizedTypographyEnabled,
      provider.navLabelBehavior,
      provider.colorSchemeVariant,
      provider.useBackgroundImage,
      provider.useTextShadowEffective,
      provider.textShadowBlur,
    );
    final ThemeData? cached = _themes[key];
    if (cached != null) return cached;
    if (_themes.length >= 4) _themes.remove(_themes.keys.first);
    return _themes[key] = buildAppTheme(provider, brightness, seed: seed);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeProvider? provider = context.watch<ThemeProvider?>();
    final String? url = context.select<PlayerProvider?, String?>(
      (p) => colorArtworkUriFor(p?.currentSong),
    );
    final (data: ThemeData ambient, target: Brightness target) =
        ambientThemeOf(context);
    final bool enabled =
        provider != null &&
        (provider.useAmStylePlayer
            ? widget._enabledInAmStyle
            : _coverColorsWanted);
    if (enabled) _requestSeed(url);
    final Color? seed = enabled ? PlayerCoverSeed.instance.color : null;
    // 两种状态保持同一棵树，开关切换时播放页不会被重建
    return AnimatedTheme(
      data: enabled
          ? _themeFor(provider, target, seed ?? provider.effectiveSeedColor)
          : ambient,
      duration: enabled ? kAppThemeAnimationDuration : Duration.zero,
      curve: kAppThemeAnimationCurve,
      child: ThemeTransitionHost(
        target: target,
        child: widget.child,
      ),
    );
  }
}
