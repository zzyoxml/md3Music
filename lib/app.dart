import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:dpad/dpad.dart';
import 'package:flutter/foundation.dart'
    show
        defaultTargetPlatform,
        kIsWeb,
        TargetPlatform;
import 'package:flutter_localizations/flutter_localizations.dart';
// material_ui 自带一份 GlobalMaterialLocalizations（与 flutter_localizations
// 同名不同库），hide 掉统一用 flutter_localizations 的官方那份。
import 'package:material_ui/material_ui.dart' hide GlobalMaterialLocalizations;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:quick_actions/quick_actions.dart';

import 'core/build_flags.dart';
import 'core/platform_capabilities.dart';
import 'core/glass/glass_layer.dart';
import 'core/glass/glass_localizations.dart';
import 'core/glass/glass_mode.dart';
import 'core/glass/glass_style.dart';
import 'core/layout/adaptive_navigator.dart';
import 'core/layout/covered_navigation.dart';
import 'core/layout/desktop_shell.dart';
import 'core/layout/page_layout.dart';
import 'core/layout/responsive_layout.dart';
import 'core/layout/responsive_shell.dart';
import 'core/layout/tv_shell.dart';
import 'core/layout/ui_density.dart';
import 'core/navigation/back_coordinator.dart';
import 'core/navigation/back_intent.dart';
import 'core/navigation/system_back_scope.dart';
import 'core/remote/tv_exit_confirm_dialog.dart';
import 'core/remote/tv_focus_highlight.dart';
import 'core/remote/tv_ime_guard.dart';
import 'core/remote/tv_ime_proxy_bridge.dart';
import 'core/remote/tv_key_repeat.dart';
// tv: 播放页返回键兜底（焦点丢回路由 FocusScope 时页内拦截器收不到按键）。
import 'core/remote/tv_player_back_focus.dart';
import 'core/services/car_with_service.dart';
import 'core/services/diagnostic_logger.dart';
import 'core/services/external_media_intent_service.dart';
import 'core/services/fm_widget_sync.dart';
import 'core/services/lock_screen_action_service.dart';
import 'core/services/login_expiry_monitor.dart';
import 'core/services/lyricon_provider_service.dart';
import 'core/services/media_notification_service.dart';
import 'core/services/music_haptics_service.dart';
import 'core/services/vivo_mix_sync.dart';
import 'core/services/voice_search_bridge.dart';
import 'core/services/wallpaper_video.dart';
import 'core/services/startup_auto_play.dart';
import 'core/services/windows_fullscreen.dart';
import 'core/services/windows_taskbar_sync.dart';
import 'core/theme/app_theme_builder.dart';
import 'core/theme/motion_constants.dart';
import 'core/utils/artwork_color_extractor.dart';
import 'core/utils/app_toast.dart';
import 'core/widgets/app_background.dart';
import 'core/widgets/desktop_input_layer.dart';
import 'core/widgets/desktop_playback_keys.dart';
import 'core/widgets/desktop_snack_host.dart';
import 'core/widgets/page_reveal_backdrop.dart';
import 'core/widgets/safe_insets_guard.dart';
import 'core/widgets/windows_window_frame.dart';
import 'data/models/playlist.dart';
import 'data/models/song.dart';
import 'data/repositories/settings_repository.dart';
import 'services/kugou_api/listen_together_models.dart';
import 'main.dart'
    show
        appNavigatorKey,
        finishWindowsAppExit,
        handleShortcut,
        pendingShortcutType,
        shortcutTabRequest;
import 'modules/discover/discover_page.dart';
import 'modules/mcp/mcp_app_features.dart';
import 'modules/mcp/mcp_confirm_dialog.dart';
import 'modules/mcp/mcp_local_library.dart';
import 'modules/mcp/mcp_player_control.dart';
import 'modules/mcp/mcp_service.dart';
import 'modules/coverflow/coverflow_page.dart';
import 'modules/coverflow/coverflow_source.dart';
import 'utils/landscape_immersive.dart';
import 'widgets/player_top_bar_actions.dart';
import 'widgets/player_top_bar_tab_dots.dart';
import 'modules/charts/charts_page.dart';
import 'modules/ip/ip_page.dart';
import 'modules/user/user_center_page.dart';
import 'modules/user/favorites_page.dart';
import 'modules/brush/brush_page.dart';
import 'modules/listen_together/listen_together_page.dart';
import 'modules/listen_together/widgets/guest_play_confirm_dialog.dart';
import 'modules/update/windows_update_dialog.dart';
import 'modules/update/windows_update_service.dart';

import 'modules/player/full_player.dart';
import 'modules/player/full_player_route.dart';
import 'modules/player/player_zen_bridge.dart';
import 'modules/player/mini_player.dart';
import 'modules/player/player_drag_overlay.dart';
import 'widgets/playlist_cover_hero.dart';
import 'widgets/player_seek_bar.dart';
import 'modules/player/cover_morph_prewarm.dart';
import 'modules/player/player_cover_morph_layer.dart';
import 'widgets/play_next_flight.dart';
import 'modules/player/player_cover_shadow.dart';
import 'modules/player/car_mode_panel.dart';
import 'modules/player/secondary_mini_player.dart';
import 'modules/playlist/playlist_page.dart';
import 'modules/search/search_page.dart';
import 'modules/settings/settings_page.dart';
import 'modules/library/library_page.dart';
import 'modules/launchpad/launchpad_page.dart';
import 'modules/login/login_page.dart';
import 'widgets/app_animation.dart';
import 'modules/onboarding/onboarding_page.dart';
import 'modules/onboarding/security_notice_page.dart';
import 'modules/onboarding/user_agreement_page.dart';
import 'modules/personal_fm/personal_fm_page.dart';
import 'modules/audiobook/audiobook_page.dart';
import 'modules/recognition/song_recognition_page.dart';
import 'modules/scene/scene_page.dart';
import 'modules/channel/channel_page.dart';
import 'modules/channel/radio_page.dart';
import 'modules/sheet/sheet_square_page.dart';
import 'providers/dlna_provider.dart';
import 'providers/favorites_provider.dart';
import 'providers/blacklist_provider.dart';
import 'providers/cloud_upload_provider.dart';
import 'providers/kugou_provider.dart';
import 'providers/listen_stats_provider.dart';
import 'providers/local_listen_stats_provider.dart';
import 'providers/library_provider.dart';
// ignore: unused_import  // 类型用于 ChangeNotifierProvider(create: ...) 的 T 推断
import 'providers/local_favorites_provider.dart';
import 'providers/player_provider.dart';
import 'providers/remote_control_provider.dart';
import 'providers/remote_storage_provider.dart';
import 'providers/playlist_collection_notifier.dart';
import 'providers/device_provider.dart';
import 'providers/grid_columns_provider.dart';
import 'providers/shortcut_config_provider.dart';
import 'providers/tab_config_provider.dart';
import 'providers/theme_provider.dart';
import 'providers/comment_display_provider.dart';
import 'providers/song_match_provider.dart';
import 'providers/car_mode_provider.dart';
import 'providers/listen_together_provider.dart';
import 'services/kugou_server.dart';
import 'widgets/dlna_casting_overlay.dart';

/// 任务控制通道（MainActivity）：`moveToBack` 挂后台、`exitApp` 停服务后
/// 结束任务回桌面。两处调用共用同一个通道名，避免字符串漂移。
const MethodChannel _taskChannel = MethodChannel('com.kupod.musicdisk/task');

class MyApp extends StatelessWidget {
  final bool showOnboarding;

  /// 首启第一屏：安全提示（账号登录加密说明 + 下载渠道警示）。
  /// 排在 [showUserAgreement] 之前，两者各有独立的已读标记。
  final bool showSecurityNotice;
  final bool showUserAgreement;
  final bool initialUseBackgroundImage;
  /// 主题模式的启动播种值：null = 从未持久化，保持 ThemeProvider 初值 ThemeMode.system。
  final ThemeMode? initialThemeMode;

  /// 可选扩展：额外注册的 Provider 列表（默认无，由宿主注入，
  /// 用于注册额外的功能 Provider）。
  final List<SingleChildWidget>? extraProviders;

  const MyApp({
    super.key,
    this.showOnboarding = false,
    this.showSecurityNotice = false,
    this.showUserAgreement = false,
    this.initialUseBackgroundImage = false,
    this.initialThemeMode,
    this.extraProviders,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) => ThemeProvider(
            initialUseBackgroundImage: initialUseBackgroundImage,
            initialThemeMode: initialThemeMode,
          ),
        ),
        ChangeNotifierProvider(create: (_) => DeviceProvider()),
        // TV 构建：遥控器模式总开关。正常构建不编入（kTvBuild=false 时整段树摇剔除）。
        if (kTvBuild) ...[
          ChangeNotifierProvider(create: (_) => RemoteControlProvider()),
        ],
        ChangeNotifierProvider(create: (_) => GridColumnsProvider()),
        ChangeNotifierProvider(create: (_) {
          final player = PlayerProvider();
          // 播放状态 → 音乐节奏震动：「App 内/始终」两档在无播放页时也要拿到
          // 播放/暂停沿。notifyListeners 只在播放/暂停/切歌等低频时机触发
          // （高频位置更新走 positionNotifier），服务内部按值去重，零成本。
          player.addListener(() {
            MusicHapticsService.instance.setPlaybackActive(player.isPlaying);
          });
          return player;
        }),
        // 本地曲库：MCP 构造时要 read 它（本地工具的真实源），故声明在 MCP 之前。
        ChangeNotifierProvider(create: (_) => LibraryProvider()),
        // AI 代理接口（MCP）：默认关闭。非惰性创建——需要在每次冷启动时读取
        // 持久化设置决定是否恢复监听，否则用户开启后必须先进一次设置页才会起服务。
        // 默认关闭时构造只做一次 SharedPreferences 读取即返回，零网络副作用。
        ChangeNotifierProxyProvider<PlayerProvider, McpService>(
          lazy: false,
          create: (context) => McpService(
            playerControl: PlayerProviderBackedControl(
              context.read<PlayerProvider>(),
            ),
            localLibrary: LibraryProviderBackedLocalSource(
              context.read<LibraryProvider>(),
            ),
            appFeatures: PlayerProviderBackedAppFeatures(
              context.read<PlayerProvider>(),
            ),
          ),
          update: (context, player, previous) =>
              previous ??
              McpService(
                playerControl: PlayerProviderBackedControl(player),
                localLibrary: LibraryProviderBackedLocalSource(
                  context.read<LibraryProvider>(),
                ),
                appFeatures: PlayerProviderBackedAppFeatures(player),
              ),
        ),
        ChangeNotifierProvider(create: (_) => RemoteStorageProvider()),
        // 云盘上传队列：应用级常驻，页面退出不中断上传
        ChangeNotifierProvider(create: (_) => CloudUploadProvider()),
        ChangeNotifierProvider(create: (_) => KugouProvider()),
        // 内容黑名单（歌曲「不感兴趣」/ 歌手「屏蔽」）：登录态/账号变化时清空缓存，
        // 防止跨账号串状态；黑名单接口按 token/userid 作用域，缓存不能跨会话复用。
        ChangeNotifierProxyProvider<KugouProvider, BlacklistProvider>(
          create: (_) => BlacklistProvider(),
          update: (_, kugou, blacklist) {
            blacklist!.syncLoginState(
              loggedIn: kugou.isLoggedIn,
              userid: kugou.userid,
            );
            return blacklist;
          },
        ),
        // 云端听歌统计（排行 /user/listen + 最近历史 /user/history）：同样
        // 按 token/userid 作用域，登录态/账号变化时清空缓存防跨账号串状态。
        ChangeNotifierProxyProvider<KugouProvider, ListenStatsProvider>(
          create: (_) => ListenStatsProvider(),
          update: (_, kugou, stats) {
            stats!.syncLoginState(
              loggedIn: kugou.isLoggedIn,
              userid: kugou.userid,
            );
            return stats;
          },
        ),
        // 本地听歌统计（本地库 play_records 聚合，不依赖登录态）：同样按
        // 登录态/账号作用域，账号变化时清缓存，防止跨账号串状态。
        ChangeNotifierProxyProvider<KugouProvider, LocalListenStatsProvider>(
          create: (_) => LocalListenStatsProvider(),
          update: (_, kugou, stats) {
            stats!.syncLoginState(
              loggedIn: kugou.isLoggedIn,
              userid: kugou.userid,
            );
            return stats;
          },
        ),
        ChangeNotifierProvider(create: (_) => FavoritesProvider()),
        ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
        // 跨页面广播「收藏的歌单」变更（详情页 → 我的收藏 tab 立即刷新）
        ChangeNotifierProvider(create: (_) => PlaylistCollectionNotifier()),
        // 主页 Tab 配置（显示/隐藏、排序）
        ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        // 桌面快捷方式配置（Android 长按图标入口的显示/隐藏、排序）
        ChangeNotifierProvider(create: (_) => ShortcutConfigProvider()),
        // DLNA 投屏
        ChangeNotifierProvider(create: (_) => DlnaProvider()),
        // 评论显示设置（字号等）
        ChangeNotifierProvider(create: (_) => CommentDisplayProvider()),
        // 本地歌曲 ↔ 在线歌曲匹配（自动匹配引擎 + 手动候选弹层的状态源）
        ChangeNotifierProvider(create: (_) => SongMatchProvider()),
        // 车机模式（常驻播放器面板的开关 / 宽度 / 停靠位置）
        ChangeNotifierProvider(create: (_) => CarModeProvider()),
        // 小米 CarWith（车机连接态 + 跟随车机深浅色 + 车机投屏歌词）。
        // **必须用 .value**：CarWithService 是进程级单例，服务自身在
        // `start()` 里负责生命周期；用默认构造会在 MultiProvider 销毁时
        // 把单例 dispose 掉，之后所有 notifyListeners 直接抛异常。
        ChangeNotifierProvider.value(value: CarWithService.instance),
        // 一起听（众乐房）：广场列表 + 房间会话（心跳/轮询/播放同步）
        ChangeNotifierProvider(create: (_) => ListenTogetherProvider()),
        // 可选扩展：宿主注入的额外 Provider（默认无）
        ...?extraProviders,
      ],
      // Windows 键鼠快捷键（空格播放/暂停、F 播放页、Esc 返回、侧键前进后退）。
      //
      // **必须挂在 MaterialApp 之外**：框架的 `space → ActivateIntent`（激活聚焦
      // 按钮）与文本层 `space → 交给 IME` 都在 Navigator 之内，且两者都会终止按键
      // 冒泡 —— 只有挂在本层才能让「按钮 / 输入框」先消费，两者都不接时才轮到
      // 播放控制。挂在页面内部（旧 DesktopShell 的做法）会抢在框架之前，
      // 桌面布局开着时搜索框打不出空格。
      //
      // 同时要留在 MultiProvider **之内**：本层要 `read<PlayerProvider>`。
      // 非 Windows 平台原样返回 child，Android / TV 的树与改动前完全一致。
      child: DesktopInputLayer(
        child: _AppView(
          showOnboarding: showOnboarding,
          showSecurityNotice: showSecurityNotice,
          showUserAgreement: showUserAgreement,
        ),
      ),
    );
  }
}

class _AppView extends StatefulWidget {
  final bool showOnboarding;
  final bool showSecurityNotice;
  final bool showUserAgreement;

  const _AppView({
    this.showOnboarding = false,
    this.showSecurityNotice = false,
    this.showUserAgreement = false,
  });

  @override
  State<_AppView> createState() => _AppViewState();
}

class _AppViewState extends State<_AppView> {
  // 封面动态取色桥接：监听 PlayerProvider 切歌 → 提取封面主色 → 注入 ThemeProvider。
  // 持有引用以便 dispose 时移除 listener（provider 销毁顺序晚于 _AppViewState）。
  PlayerProvider? _playerProvider;
  // 上一次已提取/正在提取的封面 url：同一首歌反复 notify 不重复提取，
  // 且异步提取期间切歌时丢弃过期结果（参考 AM 歌词动态取色 _lastAccentUrl 模式）。
  String? _lastCoverUrl;
  // 背景图莫奈取色桥接：监听 ThemeProvider 背景图路径变化 → 提取主色注入 seed 链。
  // 持有引用以便 dispose 时移除 listener。
  ThemeProvider? _backgroundThemeProvider;
  // 上一次已提取/正在提取的背景图路径：同一路径不重复提取。
  String? _lastBackgroundPath;
  // 桌面快捷方式配置：监听变更 → 重新注册 Android 长按图标快捷入口。
  ShortcutConfigProvider? _shortcutConfig;
  // tv: 焦点红框的唤醒入口。播放列表「自动滚到当前曲」等程序化滚动不触发
  // FocusManager 通知，静音后的 Ticker 不会跟随，红框会滞留旧位置。
  final GlobalKey<TvFocusHighlightState> _tvFocusFrameKey =
      GlobalKey<TvFocusHighlightState>();

  /// Windows F11 全局处理器的卸载函数（null = 当前平台不装）。
  ///
  /// F11 在播放页 = 切换 Zen（并连带窗口全屏），其余页面 = 切换窗口全屏。
  /// 挂在应用根而不是某个 Focus 上：桌面端焦点可能停在任意控件，全屏快捷键
  /// 不该被焦点位置左右。
  VoidCallback? _windowsF11Dispose;
  Timer? _windowsUpdateStartupTimer;

  /// 全局唯一的预测性返回协调器（整个应用生命周期只有一个观察者）。
  late final BackCoordinator _backCoordinator;

  /// 只在 Android 非 TV 接管预测手势；是否有手势由系统决定，App 内不另设开关。
  bool _predictiveBackRuntimeEnabled() {
    return !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        !kTvBuild;
  }

  @override
  void initState() {
    super.initState();
    _backCoordinator = BackCoordinator(
      isEnabled: _predictiveBackRuntimeEnabled,
    )..attach();
    // 桌面快捷方式由 ShortcutConfigProvider 配置驱动（支持排序+开关），
    // 监听其变更并重新注册 Android 长按应用图标 Shortcut items。
    // 冷启动时 provider 可能尚未异步加载完成，先按默认配置应用一次，
    // 加载完成后 notifyListeners 会再次触发重应用。
    _shortcutConfig = context.read<ShortcutConfigProvider>();
    _shortcutConfig!.addListener(_applyDesktopShortcuts);
    _applyDesktopShortcuts();
    // 处理冷启动时缓存的 shortcut 类型：
    // QuickActions.initialize 在 runApp 之前注册，但此时 Navigator 尚未就绪，
    // 因此 main.dart 把 shortcut 类型暂存到 pendingShortcutType，
    // 这里在首帧渲染后消费。
    if (pendingShortcutType != null) {
      final type = pendingShortcutType;
      pendingShortcutType = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        handleShortcut(type!);
      });
    }
    // 延迟一帧再建立封面取色桥接：ChangeNotifierProvider 惰性 create，
    // 此时 provider 实例已就绪，且不影响首帧渲染。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _setupCoverColorBridge();
      _setupBackgroundColorBridge();
      _setupFmWidgetSync();
      // Windows 任务栏进度条 + 悬停缩略图按钮：非 Windows 平台 attach 直接
      // 返回（零通道调用），因此无需在这里再判平台。
      WindowsTaskbarSync.instance.attach(context.read<PlayerProvider>());
      // 锁屏歌词卡片的投屏/队列按钮：注册 widgetAction 回调，并补投冷启动
      // 期间原生暂存的待处理动作（引擎未就绪时原生只能存 pending）。
      // ignore: discarded_futures
      LockScreenActionService.instance.attach();
      // 外部调用（文件管理器「用其他应用打开」）：注册原生推送回调，
      // 并主动拉取一次冷启动期间原生侧积压的待处理音频
      // ignore: discarded_futures
      ExternalMediaIntentService.instance.start();
      // MD3Music fork v21 车机卡片：点系统媒体卡片直达全屏歌词。冷启动残留
      // （引擎未就绪时原生只置 pending）在本帧根导航就绪后拉取一次。
      MediaNotificationService.onOpenCardLyric = _openFullPlayerOnLyrics;
      unawaited(MediaNotificationService.consumePendingOpenCardLyric().then((pending) {
        if (pending) _openFullPlayerOnLyrics();
      }));
      // 当前账号登录态后台检查：首帧后开始计时，10 分钟后首次检查，
      // 确定过期才复用账号过期弹窗（无网络/未知不弹）。
      LoginExpiryMonitor.instance.attach();
    });
    // Windows：F11 全局快捷键 + 启动时校正全屏状态镜像（原生窗口可能被
    // 上次会话/外部工具改成全屏，标题栏按钮要按真实状态显示）。
    _windowsF11Dispose = installWindowsF11Handler(
      toggleZen: PlayerZenBridge.instance.toggleZen,
    );
    if (WindowsFullscreen.supported) {
      unawaited(WindowsFullscreen.sync());
    }
    if (Platform.isWindows &&
        !widget.showOnboarding &&
        !widget.showSecurityNotice &&
        !widget.showUserAgreement) {
      _windowsUpdateStartupTimer = Timer(
        const Duration(seconds: 1),
        _checkWindowsUpdateAtStartup,
      );
    }
  }

  Future<void> _checkWindowsUpdateAtStartup() async {
    try {
      final result = await WindowsUpdateService.instance.takeInstallResult();
      if (!mounted) return;
      if (result != null) {
        showToast(result, long: true);
        // 失败结果也要继续检查尚未安装的版本，不能因此吃掉本次启动提醒。
      }
    } catch (error) {
      debugPrint('[WindowsUpdate] 读取安装结果失败：$error');
    }
    final release = await WindowsUpdateService.instance.checkForUpdate();
    if (!mounted || release == null) return;
    final context = appNavigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    await showWindowsUpdateDialog(
      context,
      release,
      onExitForUpdate: finishWindowsAppExit,
    );
  }

  /// 建立私人FM桌面小部件桥接：监听三个 provider 推送快照，并接上原生按钮回调。
  void _setupFmWidgetSync() {
    FmWidgetSync.instance.attach(
      kugou: context.read<KugouProvider>(),
      player: context.read<PlayerProvider>(),
      favorites: context.read<FavoritesProvider>(),
    );
    // MD3Music fork v39：vivo 原子随身听的列表快照（当前队列/收藏/本地）。
    VivoMixSync.instance.attach(
      player: context.read<PlayerProvider>(),
      favorites: context.read<FavoritesProvider>(),
      library: context.read<LibraryProvider>(),
    );
    // MD3Music fork v66：车机语音点歌（playFromSearch / legacy browse 搜索）。
    VoiceSearchBridge.instance.attach(
      player: context.read<PlayerProvider>(),
    );
  }

  /// MD3Music fork v21 车机卡片：直达全屏歌词页。预置「歌词页」为初始 tab——
  /// 窄屏页身份的歌词下标是 2，宽屏由 _syncTabLayout 按页身份自动换算，不用管
  /// 横竖屏差异；歌的播放状态保持不变（只是看词，不会顺手开始播放）。
  ///
  /// MD3Music fork v42（用户拍板）：车机点卡片＝打开播放页 + 落歌词 tab
  /// （宽屏布局的右窗格即歌词页）。v29/v30 的"临时铺满全屏 + 面板抑制 +
  /// 看门狗回退"一族已整体退场。
  Future<void> _openFullPlayerOnLyrics() async {
    // v34：首行守卫必须先于 context.read——冷启动消费路径经
    // consumePendingOpenCardLyric().then(_openFullPlayerOnLyrics)，旧 State 的
    // 闭包在 dispose 后仍可能在途执行（引擎复用重建窗口），无守卫会
    // 在 deactivated ancestor 上抛非受检异常并吞掉本代次深链。
    if (!mounted) return;
    final carMode = context.read<CarModeProvider>();
    await carMode.ready;
    // v32：同时等首帧屏幕判定注入（autoScreen 档的 screenIsCar 只在首帧后有
    // 真值，601ms 兜底防面板缺席）；窗口前送达的深链不再被分错支。
    await Future.any<void>([
      carMode.metricsReady,
      Future<void>.delayed(const Duration(milliseconds: 600)),
    ]);
    if (!mounted) return;
    // v43（用户拍板二次修正）：车机投屏下 App 打开的是平板双栏主壳（左发现 +
    // 右"查看详情"占位），v42 的 openFullPlayer 打错靶子。改为：优先把播放页
    // 推进最近可见的双栏右窗格（右窗格内 playerTabIndex=2 落歌词 tab）；无
    // 双栏（手机竖屏）才退回 openFullPlayer。车机忽略守卫已在 full_player_route
    // 恢复（防双实例），深链经 bypass 旁路一次。
    debugPrint('[CardLyricLink] dart open: carMode.active=${carMode.active}');
    final detailUsed = AdaptiveNav.pushDetailGlobal((_) => const FullPlayer());
    if (detailUsed) {
      debugPrint('[CardLyricLink] pushed FullPlayer into detail pane');
      return;
    }
    final navContext = appNavigatorKey.currentContext;
    if (navContext == null) {
      // 根导航器尚未附着（冷启动）：本次直达取消，避免打开无效路由。
      return;
    }
    playerTabIndex.value = 2;
    sendDockPlayerLyricsCommand();
    openFullPlayer(navContext, bypassCarGuardOnce: true);
  }

  // v42（用户拍板）：车机深链改为"打开播放页 + 右窗格歌词"后，
  // v29/v30 的面板抑制/看门狗/force 一族（_suppressPanelForCardLyrics、
  // _watchPanelReturn、_releasePanelForCardLyrics 及两个字段）整体退场。

  /// 根据 ShortcutConfigProvider 当前配置，整体替换 Android 桌面快捷方式列表。
  /// type 统一为 `action_open_<tabId>`，由 main.dart handleShortcut 路由到对应页。
  void _applyDesktopShortcuts() {
    final config = context.read<ShortcutConfigProvider>();
    const quickActions = QuickActions();
    quickActions.setShortcutItems([
      for (final s in config.visibleShortcuts)
        ShortcutItem(
          type: 'action_open_${s.id}',
          localizedTitle: s.label,
          icon: s.iconResource,
        ),
    ]);
  }

  /// 建立封面动态取色桥接：监听 PlayerProvider 切歌，把封面主色注入 ThemeProvider。
  void _setupCoverColorBridge() {
    final player = context.read<PlayerProvider>();
    _playerProvider = player;
    player.addListener(_onPlayerChanged);
    // 启动时按当前歌曲提取一次（若 App 有恢复播放）
    _onPlayerChanged();
  }

  /// 切歌回调：当前歌曲封面 url 变化时异步提取主色并注入 ThemeProvider。
  ///
  /// **仅在「封面动态取色」开启时提取**（[ThemeProvider.useCoverSeedColor]）：
  /// 该开关关闭时 `effectiveSeedColor` 优先级链根本不会消费封面色（回落到
  /// 系统壁纸色/手动色），而 palette 量化整段跑在主 isolate 上——每首歌一次
  /// 的中位数切分 + 像素直方图实测可把事件循环拖住几十~上百毫秒，与「新歌起播
  /// 时阻塞 UI」的时间点精确重合。开关开启的用户行为与此前完全一致（异步、
  /// 过过期校验照旧）。
  Future<void> _onPlayerChanged() async {
    final url = colorArtworkUriFor(context.read<PlayerProvider>().currentSong);
    if (url == _lastCoverUrl) return;
    _lastCoverUrl = url;
    if (url == null) {
      // 没有封面：清掉上一首的颜色，回落到主题色
      context.read<ThemeProvider>().setCoverSeedColor(null);
      return;
    }
    if (!context.read<ThemeProvider>().useCoverSeedColor) return;
    final color = await ArtworkColorExtractor.extract(url);
    // 过期校验：提取期间已切歌则丢弃结果（参考 AM 歌词动态取色模式）
    if (colorArtworkUriFor(context.read<PlayerProvider>().currentSong) != url) {
      return;
    }
    context.read<ThemeProvider>().setCoverSeedColor(color);
  }

  /// 建立背景图莫奈取色桥接：监听 ThemeProvider 背景图路径变化 → 提取主色注入 seed 链。
  ///
  /// 启动时按已持久化的背景图提取一次；用户更换/清除背景图时由
  /// setBackgroundImagePath 触发 notify → 重新提取或清空。
  void _setupBackgroundColorBridge() {
    final themeProvider = context.read<ThemeProvider>();
    _backgroundThemeProvider = themeProvider;
    themeProvider.addListener(_onBackgroundChanged);
    _onBackgroundChanged();
  }

  /// 背景图路径变化回调：异步提取主色并注入 ThemeProvider。
  ///
  /// 与封面取色同模式：路径变化时丢弃过期结果；提取失败（返回 null）
  /// 时把 seed 置 null，让 effectiveSeedColor 回落到后续级别。
  Future<void> _onBackgroundChanged() async {
    final themeProvider = context.read<ThemeProvider>();
    final path = themeProvider.backgroundImagePath;
    if (path == null || path.isEmpty) {
      // 清除背景图：重置上次路径与取色结果，允许下次再选同一文件时重新提取
      _lastBackgroundPath = null;
      themeProvider.setBackgroundSeedColor(null);
      return;
    }
    if (path == _lastBackgroundPath) return;
    _lastBackgroundPath = path;
    // 视频壁纸不做莫奈取色：把整个 mp4 读成字节拿去取色既无意义
    // 又会白白吃掉几十上百 MB 内存，直接清空取色结果回落到后续级别。
    if (WallpaperVideo.isVideoPath(path)) {
      themeProvider.setBackgroundSeedColor(null);
      return;
    }
    final color = await ArtworkColorExtractor.extract('file://$path');
    // 过期校验：提取期间背景图已更换/清除则丢弃结果
    if (context.read<ThemeProvider>().backgroundImagePath != path) return;
    context.read<ThemeProvider>().setBackgroundSeedColor(color);
  }

  /// TV 返回键收口：能 pop 则 pop（返回 true 表示已消费）；
  /// 根路由返回 false 交回系统默认 —— 由 [_MainLayout] 根 [PopScope]
  /// 走既有退出流程（回首页 → 弹出退出确认菜单）。
  ///
  /// **pop 之前先询问播放页**（2026-10-20 真机补的兜底）：播放页内的
  /// `TvPlayerBackInterceptor` 靠「焦点节点 → ancestors 向上」收按键，焦点一旦
  /// 丢回路由自己的 FocusScope（`primaryFocus` 变成 `_ModalScopeState Focus Scope`）
  /// 它就收不到了，返回键会直接把播放页 pop 掉 —— 用户看到的是「焦点在列表上
  /// 按返回键，播放页直接关了」。这里先让播放页把焦点交还播放键并消费这次返回；
  /// 它没救（不在播放页 / 焦点已在控制区）才真正 pop。
  bool _handleTvBack() {
    if (TvPlayerBackFallback.instance.requestPlayFocus()) return true;
    final navigator = appNavigatorKey.currentState;
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
      return true;
    }
    return false;
  }

  /// tv: TV 构建下的内容子树作用域（仅 kTvBuild 分支调用，正常构建树摇剔除）。
  ///
  /// 由外到内两层：
  /// 1. [MediaQuery]：正文缩放下限 [kTvMinTextScale]。上游 [DisplayScaleScope]
  ///    已把系统字体缩放钉在 [1.0, kMaxSystemTextScale]，本层在其结果上再抬
  ///    下限 → 有效区间 [1.15, 1.30]。注意必须在 Builder 内取继承的
  ///    MediaQuery（拿到的是显示大小缩放后的数据），copyWith 只改 textScaler、
  ///    其余字段原样透传，不碰「显示大小」的 FittedBox 缩放体系；
  /// 2. [Dpad.wrap]：dpad 遍历引擎（传参不变，仍收 builder 的 context）。
  /// 3. [TvFocusHighlight]：焦点红框，叠在引擎之上、内容之下（IgnorePointer
  ///    不拦按键）。替代 dpad 的 `debugOverlay`——那个开关是整体的，一开就把
  ///    调试标签（region/尺寸）一起画出来，且 release 下自动关闭导致 release
  ///    包完全没有焦点指示。TV 没有光标，焦点框是硬需求，故自绘并在正式包保留。
  ///    焦点切换时红框**连贯滑行 + 半径形变**（见该组件的类注释与
  ///    `tv_focus_frame_animation.dart`）；滚动 / 路由转场期间贴合不拖影。
  ///
  /// 原先这里还有一层 overscan 安全边距（[kTvOverscanInset]，曾按 10-foot
  /// 指标给内容留 48dp），实测在无过扫描的设备（平板/手机，以及多数现代
  /// 零间隙屏电视）上表现为四条纯黑边，且与铺满整屏的背景层不同色、观感
  /// 突兀，已于 2026-10-04 移除。若日后在真过扫描的老电视上发现边缘被裁，
  /// 优先用比例自适应（按屏宽取约 5%、封顶 [kTvOverscanInset]）而不是固定
  /// 48dp 恢复。焦点特效溢出由 Dpad.wrap 的 scrollPadding(64) 兜底。
  Widget _tvContentScope(BuildContext context, Widget? child) {
    // tv: 输入法会话桥（见 TvImeProxyBridge）：本层常驻 MaterialApp.builder
    // 子树，把「输入框是否持焦」(kTextInputFocused) 转发给原生代理 View
    // (TvImeProxyView)，让低内存 Android TV（config_preventImeStartupUnlessText
    // Editor=true，Flutter #177360）肯给本窗口绑定输入法会话——否则遥控器按键
    // 一个都到不了软键盘，无法选字。非 TV 构建整体不编入。
    return TvImeProxyBridge(
      child: Builder(
        builder: (mqContext) {
          final mq = MediaQuery.of(mqContext);
          return MediaQuery(
            data: mq.copyWith(
              textScaler: mq.textScaler.clamp(
                minScaleFactor: kTvMinTextScale,
                maxScaleFactor: kMaxSystemTextScale,
              ),
            ),
            child: Stack(
              children: [
              // tv: 滚动不产生 FocusManager 通知——播放列表切歌后的「自动滚到
              // 当前曲」等程序化 animateTo 在红框 Ticker 静音后不会被跟随，红框
              // 会滞留旧位置（焦点与页面元素错位）。统一接住滚动通知唤醒红框；
              // 唤醒只在已静音时生效，不会打断正在进行的滑行（见 wake 的注释）。
              NotificationListener<ScrollNotification>(
                onNotification: (_) {
                  _tvFocusFrameKey.currentState?.wake();
                  return false;
                },
                // dpad 遍历引擎。debugOverlay 传 false：它开启后会连同红框一起
                // 画出调试标签（`region: … 112×112`，dpad root.dart:499+），
                // 且该开关是整体的、无法只关标签。焦点框改由下面的
                // [TvFocusHighlight] 自绘（同规格红框、无标签），正式包也保留
                // —— TV 没有光标，焦点可见是硬需求。
                child: Dpad.wrap(
                  theme: const DpadThemeData(
                    // tv: 焦点视觉只保留 [TvFocusHighlight] 的描边框，不再叠加
                    // dpad 自带的辉光阴影——两者并存会在控件外多一圈光晕，
                    // 遮住相邻的细边框/分割线，且滚动时阴影与描边不同步。
                    // 传空列表而非依赖默认值（默认含 scale + border 两项）。
                    effects: <DpadEffect>[],
                    scrollPadding: 64,
                  ),
                  onBack: _handleTvBack,
                )(
                  context,
                  // tv: 输入法保活守卫（见 TvImeGuard）：包在 Dpad 之内、
                  // TvKeyRepeatLayer 之外。按键沿 primaryFocus 向上冒泡时本层
                  // 先于 dpad 根部 Shortcuts 拿到方向键，输入框持焦时把四方向
                  // 键就地吃掉——防止 dpad「单行输入框上下键=移出字段」的逃逸
                  // 把 TextField 挤失焦、连带收起系统输入法（TV 键盘"一按就
                  // 没"的直接触发层；Flutter #177360 同族）。退出输入框靠 BACK。
                  TvImeGuard(
                    child: TvKeyRepeatLayer(
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
              // 焦点红框叠在最上层（IgnorePointer，不拦按键）。
              Positioned.fill(child: TvFocusHighlight(key: _tvFocusFrameKey)),
            ],
          ),
        );
      },
    ),
    );
  }

  /// tv: 遥控媒体键兜底（播放/暂停/切歌）。播放中的媒体键正常由前台 media3
  /// 会话消费（fork AudioPlayer.java onPlayerCommandRequest → App 队列，阶段6），
  /// 不会走到这里；本层覆盖「无活跃会话 / 媒体通知 controller 未连接」时按键
  /// 落到 Activity 窗口、进入 Flutter 按键管线的情形。带 [TvMediaKey] 日志，
  /// 真机上用于判定按键被哪一层消费（AGENTS §0.1：以日志为准）。
  Widget _tvMediaKeyFallback(Widget child) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause):
            _tvMediaTogglePlay,
        const SingleActivator(LogicalKeyboardKey.mediaPlay): _tvMediaPlay,
        const SingleActivator(LogicalKeyboardKey.mediaPause): _tvMediaPause,
        const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () =>
            _tvMediaSkip(next: true),
        const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () =>
            _tvMediaSkip(next: false),
      },
      child: child,
    );
  }

  void _tvMediaTogglePlay() {
    final p = _playerProvider;
    if (p == null || p.currentSong == null) return;
    // ignore: avoid_print
    print('[TvMediaKey] playPause isPlaying=${p.isPlaying}');
    // ignore: discarded_futures
    p.isPlaying ? p.pause() : p.resume();
  }

  void _tvMediaPlay() {
    final p = _playerProvider;
    if (p == null || p.currentSong == null) return;
    if (p.isPlaying) return;
    // ignore: avoid_print
    print('[TvMediaKey] play');
    // ignore: discarded_futures
    p.resume();
  }

  void _tvMediaPause() {
    final p = _playerProvider;
    if (p == null || p.currentSong == null) return;
    if (!p.isPlaying) return;
    // ignore: avoid_print
    print('[TvMediaKey] pause');
    // ignore: discarded_futures
    p.pause();
  }

  void _tvMediaSkip({required bool next}) {
    final p = _playerProvider;
    if (p == null || p.currentSong == null) return;
    // ignore: avoid_print
    print('[TvMediaKey] skip ${next ? 'next' : 'previous'}');
    if (next) {
      // ignore: discarded_futures
      p.next();
    } else {
      // ignore: discarded_futures
      p.previous();
    }
  }

  @override
  void dispose() {
    _backCoordinator.dispose();
    _windowsUpdateStartupTimer?.cancel();
    _windowsF11Dispose?.call();
    _windowsF11Dispose = null;
    // v32：命令回调一并摘除——旧 State 的闭包引用已销毁 context，若引擎
    // 复用重建后首帧前的深链恰好到达，会读到失效 context；置空后这类深链
    // 不清 pending，由重建后的 _AppView postFrame 消费兜底补开。
    MediaNotificationService.onOpenCardLyric = null;
    // v40：原子随身听列表同步一并解绑（去抖 Timer、provider 监听、点播回调）。
    VivoMixSync.instance.dispose();
    // v66：语音点歌回调一并摘除（旧 State 的闭包不得滞留）。
    VoiceSearchBridge.instance.dispose();
    LoginExpiryMonitor.instance.detach();
    _shortcutConfig?.removeListener(_applyDesktopShortcuts);
    _playerProvider?.removeListener(_onPlayerChanged);
    _backgroundThemeProvider?.removeListener(_onBackgroundChanged);
    WindowsTaskbarSync.instance.detach();
    super.dispose();
  }

  /// 实际喂给 MaterialApp 的主题档：CarWith 覆盖值优先于用户选的档位。
  ///
  /// **取值必须在 build 里 watch**：`themeOverride` 由 2 秒心跳 / 回前台在连接态
  /// 翻转时更新，不订阅就只是「当场读一次」——车机切深/浅色时这里不会重建，
  /// 主题永远不动。
  /// 覆盖值为 null（没勾「跟随CarWith」/ 勾了但没连车机）时回到用户自己选的档，
  /// 上游行为逐字不变。
  /// provider 由上面 MyApp 的 MultiProvider 注册，本 widget 在其子树内，
  /// 故 watch 成立（与本方法下方取 ThemeProvider 的写法同源）。
  ThemeMode _effectiveThemeMode(
    BuildContext context,
    ThemeProvider themeProvider,
  ) {
    final carWith = context.watch<CarWithService>();
    return carWith.themeOverride ?? themeProvider.themeMode;
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();

    return BackCoordinatorScope(
      coordinator: _backCoordinator,
      child: MaterialApp(
      title: '酷播音碟',
      debugShowCheckedModeBanner: false,
      // prism（液态玻璃）组件自带文案（搜索框 / 上下文菜单等）必须能取到
      // UiLocalizations，否则会 assert。Material / Widgets 本地化显式补全：
      // 自定义 delegates 列表会**替换** MaterialApp 的默认委托（不是合并），
      // 缺了它们 framework 弹层（时间/日期选择器等）文案回退英文且可能 assert。
      // locale 钉 zh：应用为纯中文，framework 文案不随系统语言变英文。
      localizationsDelegates: const [
        GlassUiLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      locale: const Locale('zh'),
      // 同时传 theme 和 darkTheme，并根据 ThemeProvider.effectiveSeedColor
      // 动态生成（支持「莫奈色」开关切换系统主色）。
      // darkTheme 额外接收 useOledBlack 开关，开启时 surface 系列覆盖为纯黑。
      // fontFamily 透传给 ThemeData，影响所有 Material Widget 的默认字体。
      // 启用自定义背景图时，通过 [buildAppTheme] 把主要表面改为透明，
      // 让底层 AppBackgroundLayer 的模糊背景图透出。
      theme: buildAppTheme(themeProvider, Brightness.light),
      darkTheme: buildAppTheme(themeProvider, Brightness.dark),
      themeMode: _effectiveThemeMode(context, themeProvider),
      // 封面取色驱动的主题切换（切歌 → 封面主色 → ThemeProvider → 这里）在
      // 视频观感里明显慢于封面滑动：封面先滑到位、标题随后、背景色最后收敛。
      // MaterialApp 内建 AnimatedTheme 的默认 200ms 太快，拉长到 520ms 后
      // 三层编排的先后顺序才看得出来。
      //
      // **这是全局改动**：手动切深色模式、换主题色等也会走 520ms。若验收时
      // 觉得其它入口变拖沓，把它调回 300ms 左右即可（只影响观感，不影响正确性）。
      themeAnimationDuration: kAppThemeAnimationDuration,
      themeAnimationCurve: kAppThemeAnimationCurve,
      // 根据主题设置系统导航栏颜色
      builder: (context, child) {
        // 全局「显示大小」：整个 App 唯一的缩放点，页面侧一律直接写 dp。
        // 包在最外层，所以背景层、Navigator（全部路由）、Overlay（对话框 /
        // 底部弹层 / 菜单）、DLNA 与拖拽覆盖层都在作用域内。
        // MCP 写操作确认弹窗宿主：覆盖在整棵 App 之上（含全部路由与 Overlay），
        // 外部 AI 触发需要二次确认的写工具时在此弹出裁决对话框。
        final Widget content = McpConfirmationDialogHost(
          child: DisplayScaleScope(
            scale: context.watch<ThemeProvider>().displayScale,
            child: SafeInsetsGuard(
              child: _SystemUiUpdater(
                child: Stack(
                  children: [
                    if (Platform.isWindows)
                      Positioned.fill(
                        child: ColoredBox(
                          color: Theme.of(context).colorScheme.surface,
                        ),
                      ),
                    // 全局背景层（主页/底层背景）：复用 AppBackground 组件。
                    // 二级页面由路由过渡内嵌 AppBackground，随页面位移入场。
                    Positioned.fill(child: AppBackground()),
                    // 车机模式：把整棵 Navigator 与常驻播放器面板并排。
                    // 必须包在 Navigator **之外**（就是这里）——面板要同时覆盖
                    // push 出来的所有二级页面，放进任何路由内部都覆盖不到。
                    // 未开启车机模式（或当前页面声明抑制）时本组件原样返回 child，
                    // 布局与改动前完全一致。
                    // material_ui 兼容桥：chewie / dynamic_color / cached_network_image 等第三方包
                    // 仍导入 package:flutter/material.dart，其 Theme.of(context) 取不到本项目的
                    // material_ui 主题。本桥把 ThemeData / MaterialLocalizations 提供给它们。
                    // 官方定位为过渡工具，待依赖全部迁移到 material_ui 后移除。
                    // 本 Material 只包 **app 内容**（Navigator）。顶层悬浮层在同级的
                    // 另一个 Material 里，理由见下面「顶层悬浮层组」。
                    WindowsWindowFrame(
                      child: Material(
                        type: MaterialType.transparency,
                        // 桌面方向键播放控制（↑↓ 应用音量 / ←→ 快进快退）。
                        //
                        // **必须挂在这里（`MaterialApp.builder` 之内），不能像
                        // 空格 / F / Esc 那样挂到 `MaterialApp` 之外**：裸方向键
                        // 已被框架 `WidgetsApp.defaultShortcuts` 绑成
                        // `DirectionalFocusIntent`（焦点遍历），而那个 `Shortcuts`
                        // 包着本 builder 的产物（`widgets/app.dart` 的
                        // `Shortcuts(... child: builder(context, routing))`）。
                        // 挂在外面永远收不到；挂在这里既比默认遍历先拿到按键，
                        // 又仍在 Navigator 之上 —— 全部路由、弹层与车机面板都覆盖到。
                        // 非 Windows 原样返回 child（TV / Android 树零变化）。
                        child: DesktopPlaybackKeys(
                          child: CarModePanel(
                            // ignore: deprecated_member_use
                            child: MaterialUiCompatibilityBridge(
                              // TV 构建：dpad 遍历引擎（区域记忆 + 束流遍历 + 聚焦特效 +
                              // 返回键收口 + debugOverlay 调试高亮）。正常构建不包。
                              // tv: TV 构建再叠加 10-foot 内容作用域（overscan 安全边距
                              // + 正文缩放下限，见 [_tvContentScope]），Dpad 引擎包在
                              // 最内层。正常构建仍走 child! 原分支，树与改动前一致。
                              child: kTvBuild
                                  ? _tvMediaKeyFallback(
                                      _tvContentScope(context, child),
                                    )
                                  : child!,
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 顶层悬浮层组：**必须留在 WindowsWindowFrame 之外**。
                    //
                    // Frame 在 Windows 上是一条 32dp 标题栏 + `Expanded` 正文
                    //（见 windows_window_frame.dart）。而探针（封面探针 / MiniPlayer /
                    // 底栏）量到的矩形都在 App 级「设计像素锚点」空间（含标题栏，
                    // 见 ui_density.dart 的 DisplayScaleReference）；浮层若挂在 Frame
                    // 内部，就会把锚点坐标当正文局部坐标画 —— 表现为封面飞行动画
                    // 整段低 32dp、落位时向上跳，「下一首播放」跳水球与底栏形态
                    // 交棒同理。只把 app 内容交给 Frame，浮层与锚点同空间才逐像素对齐。
                    //
                    // 透明 Material：这些浮层不在任何 Scaffold 内，其内部 InkWell 的
                    // tapDown 取不到 Material 祖先会直接抛 "Null check operator used
                    // on a null value"（Material.of，诊断日志 2026-10-16 09:40/09:55
                    // 实证），点按被吞掉。根级挂一层 MaterialType.transparency 修复
                    // 这一类崩溃：最近匹配规则下，页面内已有的 Material 完全不受影响。
                    Positioned.fill(
                      child: Material(
                        type: MaterialType.transparency,
                        child: Stack(
                          children: [
                            // Windows 端全局提示（showToast 的 SnackBar 形态）：与其它
                            // 顶层浮层同处 App 级坐标空间（宿主内部自行下移 32dp 躲开
                            // 标题栏），与路由无关——页面切换 / pop 后提示照常显示。
                            // 仅 Windows 挂载，Android / TV / Web 的通知路径不经过这里。
                            if (Platform.isWindows) const DesktopSnackHost(),
                            DlnaCastingOverlay(),
                            // 上滑拖拽跟手覆盖层（在 Navigator 之上，拖拽期间显示预览）
                            PlayerDragOverlay(),
                            // 封面连贯形变层：必须排在 PlayerDragOverlay **之后**，
                            // 否则形变中的封面会被跟手预览页盖住。
                            PlayerCoverMorphLayer(),
                            // 封面形变飞行层纹理预热宿主：只喂输入 / 挂监听，不绘制。
                            // 放顶层是因为冷启动从未进过播放页也要能预热
                            //（迷你条不是常驻挂载）。
                            const CoverMorphPrewarmHost(),
                            // 歌单封面连贯过渡的 pane 路径飞行层（详情面板嵌套
                            // Navigator 内的 push 没有 HeroController 观察者，框架
                            // Hero 不飞，由该层自绘；根 Navigator 路径走框架 Hero）。
                            PlaylistCoverFlightLayer(),
                            // 「下一首播放」封面跳水动画层：与形变层同处设计像素空间，
                            // 必须排在最末（球要画在最上面，越过形变层与歌单封面飞行层）。
                            PlayNextFlightLayer(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        // 液态玻璃宿主层：只在外层增减 Scope/Host，content 作为 child 传入，
        // 开关切换不会重建整棵子树。关闭时 GlassLayer 原样返回 content。
        // 档位（标准/极致/自定义）与自定义覆盖一起订阅：设置页切换或拖动参数时
        // 即时重建玻璃宿主。自定义档的参数面板在任何档位都能调，数据持久保留，
        // 仅自定义档生效（非自定义档由 glassPillStyleOf 忽略）。
        return ListenableBuilder(
          listenable: Listenable.merge([
            kLiquidGlassEnabled,
            kGlassTier,
            kGlassStyleOverrides,
          ]),
          builder: (context, child) => GlassLayer(
            enabled: kLiquidGlassEnabled.value,
            tier: kGlassTier.value,
            child: child!,
          ),
          child: content,
        );
      },
      navigatorKey: appNavigatorKey,
      navigatorObservers: [_backCoordinator.registry.rootObserver],
      // 优先级：未看安全提示 → 安全提示页；未同意协议 → 协议页；
      // 否则未完成新手引导 → 引导页；否则主页。
      initialRoute: widget.showSecurityNotice
          ? '/security_notice'
          : (widget.showUserAgreement
                ? '/user_agreement'
                : (widget.showOnboarding ? '/onboarding' : '/')),
      routes: {
        // '/' 不在 routes 注册，改在 onGenerateRoute 创建（默认转场）。
        // launcher 式背景缩放由 _MainLayout 内部的内容区包装承担（见 _buildBody）。
        '/search': (_) => const SearchPage(),
        '/library': (_) => const LibraryPage(),
        '/settings': (_) => const SettingsPage(),
        // 发现页右上角头像点击跳转入口（push 独立路由，与底部 tab 中的实例并存无冲突）
        '/user': (_) => const UserCenterPage(),
        '/player': (_) => const FullPlayer(),
        '/personal_fm': (_) => const PersonalFmPage(),
      },
      onGenerateRoute: (settings) {
        if (settings.name == '/onboarding') {
          return PageRouteBuilder(
            pageBuilder: (_, _, _) => const OnboardingPage(),
            transitionsBuilder: (_, animation, _, child) {
              return FadeTransition(opacity: animation, child: child);
            },
            transitionDuration: M3ExpressiveMotion.emphasisDuration,
          );
        }
        if (settings.name == '/security_notice') {
          // 首启第一屏：安全提示。点「下一步」→ 用户协议（未同意过）或直接进
          // 引导/主页；pushReplacement 保证返回键不会退回本页。
          return PageRouteBuilder(
            pageBuilder: (_, _, _) => SecurityNoticePage(
              isFirstLaunch: true,
              onAgreed: () {
                appNavigatorKey.currentState?.pushReplacementNamed(
                  widget.showUserAgreement
                      ? '/user_agreement'
                      : (widget.showOnboarding ? '/onboarding' : '/'),
                );
              },
            ),
            transitionsBuilder: (_, animation, _, child) {
              return FadeTransition(opacity: animation, child: child);
            },
            transitionDuration: M3ExpressiveMotion.emphasisDuration,
          );
        }
        if (settings.name == '/user_agreement') {
          // 协议页：首次启动时点击"下一步" → 推送新手引导；已同意过则跳过引导直达主页
          return PageRouteBuilder(
            pageBuilder: (_, _, _) => UserAgreementPage(
              isFirstLaunch: true,
              onAgreed: () {
                // 用 pushReplacement 替换协议页，next 路由由 isFirstLaunch 决定
                // 避免新协议栈里残留协议页（用户按返回能跳过）
                appNavigatorKey.currentState?.pushReplacementNamed(
                  widget.showOnboarding ? '/onboarding' : '/',
                );
              },
            ),
            transitionsBuilder: (_, animation, _, child) {
              return FadeTransition(opacity: animation, child: child);
            },
            transitionDuration: M3ExpressiveMotion.emphasisDuration,
          );
        }
        if (settings.name == '/') {
          return MaterialPageRoute<void>(builder: (_) => const _MainLayout());
        }
        if (settings.name == '/playlist') {
          final playlist = settings.arguments as Playlist;
          return PageRouteBuilder(
            pageBuilder: (_, _, _) => PlaylistPage(playlist: playlist),
            transitionsBuilder: (_, animation, _, child) {
              return FadeTransition(opacity: animation, child: child);
            },
          );
        }
        return null;
      },
    ),
    );
  }
}

/// 根据主题更新系统 UI（状态栏和导航栏颜色）
class _SystemUiUpdater extends StatefulWidget {
  final Widget child;

  const _SystemUiUpdater({required this.child});

  @override
  State<_SystemUiUpdater> createState() => _SystemUiUpdaterState();
}

class _SystemUiUpdaterState extends State<_SystemUiUpdater>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 冷启动先种一次手机系统深浅色：CarWithService 的 themeOverride 要
    // 「车机报深色 **或** 手机系统报深色」之一成立，而它自己无从知道手机侧的值，
    // 只能由本观察者喂进来。不种的话首帧到第一次系统回调之间那几秒，
    // 车机连着且车机是浅色时覆盖值会一直按 light 处理（值本身是对的，
    // 但心跳首轮读数与它比对齐会慢一轮）。updateSystemDark 内部按值去重。
    CarWithService.instance.updateSystemDark(_platformIsDark());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateSystemUi();
  }

  @override
  void didChangePlatformBrightness() {
    // 系统深浅色翻转（用户手动切、或跟随时间自动切）→ 喂给 CarWithService。
    // 它只在「勾了跟随CarWith 且正连着车机」时才参与 themeOverride，
    // 没连车机时这条链一个通知也不发，上游行为逐字不变。
    CarWithService.instance.updateSystemDark(_platformIsDark());
  }

  /// 手机系统当前是否深色。
  ///
  /// 走 `platformDispatcher` 而不是 `Theme.of(context).platformBrightness`：
  /// 本方法要在 initState 里播种一次，而 initState 阶段还不该依赖 inherited
  /// widget（那时订阅关系没建好）。dispatcher 是普通 getter，不依赖上下文，
  /// 读到的就是系统当前值；测试环境（TestWidgetsFlutterBinding）默认 light，
  /// 不会抛。
  bool _platformIsDark() =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
      Brightness.dark;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 当应用从后台恢复或从其他页面返回时，恢复系统 UI
    if (state == AppLifecycleState.resumed) {
      _updateSystemUi();
      // 回前台补一轮连接态读数：心跳只在「勾着且本平台可读」时存在，
      // 进程被挂起期间车机可能已经连上/断开/换了深浅色，这里当场对齐一次，
      // 不等下一次心跳（否则用户会看到主题滞后两三秒才翻）。
      CarWithService.instance.refreshNow();
    }
  }

  void _updateSystemUi() {
    // 封面流页横屏实际沉浸中：保留 SystemUiMode.immersiveSticky，
    // 不覆盖系统栏模式（否则方向变化等 rebuild 会冲掉沉浸设置）。
    // 用「实际生效」标志：用户请求沉浸但切到其他 tab/竖屏时仍需恢复系统栏样式。
    if (kCoverFlowImmersiveActive.value) return;
    // 播放器 Zen 沉浸生效中：保留 immersiveSticky，不被主界面 edgeToEdge 覆盖
    // （否则亮屏 resumed 会把状态栏重新显示出来）。
    if (kPlayerZenImmersiveActive.value) return;
    // 播放器横屏沉浸（非 Zen）生效中：同 Zen，保留 immersiveSticky 不被覆盖。
    if (kPlayerLandscapeImmersiveActive.value) return;
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;

    // 主界面使用 edgeToEdge：状态栏与底部导航条（小横条）完全透明并悬浮在
    // 内容之上，App 内容延伸到系统栏后面。底部留白由各自组件消费系统 inset：
    // NavigationBar 内部自带 SafeArea(top:false)，MiniPlayer 用
    // SafeArea(bottom:true)（无底栏时生效，Scaffold 有 bottomNavigationBar
    // 时会先移除 body 的 bottom padding，两者不会重复留白）。
    //
    // 不再用 SystemUiMode.manual + systemNavigationBarColor：targetSdk 35 起
    // Android 15+ 强制 edge-to-edge 并忽略该颜色，manual 只会造成新旧系统
    // 表现不一致。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
        systemNavigationBarIconBrightness: isDark
            ? Brightness.light
            : Brightness.dark,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _MainLayout extends StatefulWidget {
  const _MainLayout();

  @override
  State<_MainLayout> createState() => _MainLayoutState();
}

/// 播放頁展開時縮小整個 tab 區。
///
/// 底欄放在一級頁裡時，一級頁由自己縮放內容（底欄不跟著縮）；只有二級頁蓋滿後
/// 才整區縮放。
class _ShellRevealBackdrop extends StatelessWidget {
  const _ShellRevealBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final covered = RootNavigationScope.of(context) != null;
    return ValueListenableBuilder<double>(
      valueListenable: kSecondaryCoverProgress,
      child: child,
      builder: (context, cover, child) => PageRevealBackdrop(
        expansion: covered && cover < 1
            ? const AlwaysStoppedAnimation<double>(0)
            : playerExpansion,
        child: child!,
      ),
    );
  }
}

class _MainLayoutState extends State<_MainLayout>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  int _selectedIndex = 0;
  final _responsiveShellKey = GlobalKey<ResponsiveShellState>();

  /// 桌面外壳句柄：横屏平板布局下由根 [PopScope] 调用其 [DesktopShellState.maybePop]
  /// 先回退当前 Tab 的中央内容栈（见横屏平板重设计计划 4.4 / 六）。
  final GlobalKey<DesktopShellState> _desktopShellKey =
      GlobalKey<DesktopShellState>();

  /// 注册给 [DesktopInputRouter] 的两个出口（dispose 时按 identical 只清自己那份）。
  Future<bool> Function()? _desktopBackHandler;
  bool Function()? _desktopForwardHandler;

  /// 预测性返回解析器：与 [_dispatchBack] 和壳层 `maybePop` 顺序逐条对齐，
  /// 只读栈状态、不执行动作。仅负责回答“这次返回的真实第一目标”。
  late final BackIntentResolver _backIntentResolver = _resolveBackIntent;
  BackCoordinator? _predictiveBackCoordinator;

  /// 上一次同步的沉浸状态，避免重复调用 SystemChrome（幂等去重）。
  bool _immersiveSynced = false;

  /// 当前 tab 是否停在二级页面（及以后），由 [ResponsiveShell] 的
  /// `_scheduleDepthReport` 定级后上报：只看「中央栈有 push 出来的页面路由 ∨
  /// 双栏详情面板独占整宽」两条路由事实，**不看标题对齐**。底栏在壳层之外，内层页面
  /// 盖不住它，只能靠这个标志收起；回到一级页面时自动恢复。
  bool _secondaryPageOnTop = false;

  /// 词幕连接失败弹窗展示中标记，防止连发 connect_failed 时重复弹窗。
  bool _lyriconFailDialogShown = false;

  /// 一起听听众起播确认窗展示中标记：连点/多入口并发时只允许一个确认窗。
  bool _roomGuestPlayDialogOpen = false;

  /// 退出中标记：防止重复触发退出流程。
  bool _isExiting = false;

  /// 根据 tab id 构建对应页面 Widget。
  ///
  /// [activationCount] 是壳层维护的「该 tab 被切到的次数」令牌：每次切到该
  /// tab 递增，交给 [ContentEntrance.replayToken] —— 令牌变化时重播入场。
  /// `IndexedStack` 保活让已访问过的 tab 不再重建，没有这个令牌，第二次
  /// 切回就是硬切（issue #279）。
  Widget _buildPageForTab(String tabId, int activationCount) {
    // 统一在 tab 页外层包 ContentEntrance：向上淡入滑动（400ms, easeOutCubic），
    // 与本地音乐 SongsPage 的入场动画一致。
    // 首次构建时播放；之后靠 activationCount 令牌在每次切回时重播。
    // 与外层 AnimatedSwitcher 的左右滑动叠加，形成"内容上浮 → 页面滑入"的层次感。
    Widget page;
    switch (tabId) {
      case 'launchpad':
        page = LaunchPadPage(
          onTabSelected: _switchToTab,
          onTabEnabled: _enableAndSwitchToTab,
          onTabUnpinned: _unpinTab,
          onTabOpened: _openTabAsPage,
        );
        break;
      case 'discover':
        page = const DiscoverPage();
        break;
      case 'coverflow':
        page = CoverFlowPage(
          onBack: () => unawaited(_dispatchBack(allowExitAtRoot: false)),
        );
        break;
      case 'library':
        page = const LibraryPage();
        break;
      case 'favorites':
        page = const FavoritesPage();
        break;
      case 'fm':
        page = const PersonalFmPage();
        break;
      case 'search':
        // Tab 模式：SearchPage 自包悬浮宿主，一级形态自动退化交由 MiniPlayer 承载
        page = const SearchPage();
        break;
      case 'charts':
        page = const ChartsPage();
        break;
      case 'ip':
        page = const IpPage();
        break;
      case 'recognition':
        // Tab 模式：SongRecognitionPage 自包悬浮宿主，一级形态自动退化交由 MiniPlayer 承载
        page = const SongRecognitionPage();
        break;
      case 'audiobook':
        page = const AudiobookPage();
        break;
      case 'scene':
        page = const ScenePage();
        break;
      case 'channel':
        page = const ChannelPage();
        break;
      case 'radio':
        page = const RadioPage();
        break;
      case 'sheet':
        page = const SheetSquarePage();
        break;
      case 'brush':
        page = const BrushPage();
        break;
      case 'listen_together':
        page = const ListenTogetherPage();
        break;
      case 'settings':
        page = const SettingsPage();
        break;
      case 'user':
        page = const UserCenterPage();
        break;
      default:
        page = const SizedBox.shrink();
    }
    return ContentEntrance(
      // 壳层每次切到该 tab 递增 activationCount：令牌变化即重播入场
      //（IndexedStack 保活下首次播放后不再重建，见 issue #279）。
      replayToken: activationCount,
      child: page,
    );
  }

  /// 根据 tab id 获取对应的 NavigationDestination 图标。
  /// 不使用 selectedIcon（Flutter 原生内部为硬切，无过渡动画），
  /// 改由 _AnimatedTabIcon 在选中变化时做缩放弹跳，使切换更生动。
  NavigationDestination _buildDestination(TabItem tab, int index) {
    final isSelected = index == _selectedIndex;
    switch (tab.id) {
      case 'launchpad':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.grid_view_outlined,
            filledIcon: Icons.grid_view,
          ),
          label: tab.label,
        );
      case 'discover':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.explore_outlined,
            filledIcon: Icons.explore,
          ),
          label: tab.label,
        );
      case 'coverflow':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.album_outlined,
            filledIcon: Icons.album,
          ),
          label: tab.label,
        );
      case 'library':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.library_music_outlined,
            filledIcon: Icons.library_music,
          ),
          label: tab.label,
        );
      case 'favorites':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.favorite_outline,
            filledIcon: Icons.favorite,
          ),
          label: tab.label,
        );
      case 'fm':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.radio_outlined,
            filledIcon: Icons.radio,
          ),
          label: tab.label,
        );
      case 'search':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.search_outlined,
            filledIcon: Icons.search,
          ),
          label: tab.label,
        );
      case 'charts':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.leaderboard_outlined,
            filledIcon: Icons.leaderboard,
          ),
          label: tab.label,
        );
      case 'ip':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.edit_note_outlined,
            filledIcon: Icons.edit_note,
          ),
          label: tab.label,
        );
      case 'recognition':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.mic_none_outlined,
            filledIcon: Icons.mic,
          ),
          label: tab.label,
        );
      case 'audiobook':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.auto_stories_outlined,
            filledIcon: Icons.auto_stories,
          ),
          label: tab.label,
        );
      case 'scene':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.landscape_outlined,
            filledIcon: Icons.landscape,
          ),
          label: tab.label,
        );
      case 'channel':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.podcasts_outlined,
            filledIcon: Icons.podcasts,
          ),
          label: tab.label,
        );
      case 'radio':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.cell_tower_outlined,
            filledIcon: Icons.cell_tower,
          ),
          label: tab.label,
        );
      case 'sheet':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.queue_music_outlined,
            filledIcon: Icons.queue_music,
          ),
          label: tab.label,
        );
      case 'brush':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.swipe_outlined,
            filledIcon: Icons.swipe,
          ),
          label: tab.label,
        );
      case 'listen_together':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.groups_outlined,
            filledIcon: Icons.groups,
          ),
          label: tab.label,
        );
      case 'settings':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.settings_outlined,
            filledIcon: Icons.settings,
          ),
          label: tab.label,
        );
      case 'user':
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.person_outlined,
            filledIcon: Icons.person,
          ),
          label: tab.label,
        );
      default:
        return NavigationDestination(
          icon: _AnimatedTabIcon(
            selected: isSelected,
            outlinedIcon: Icons.circle_outlined,
            filledIcon: Icons.circle,
          ),
          label: tab.label,
        );
    }
  }

  NavigationRailDestination _buildRailDestination(TabItem tab) {
    // 横屏侧栏文字跟随设置页「底部导航栏文字」三档：由
    // CompactNavigationRail 按 labelBehavior 决定是否渲染。这里始终传真实标题
    //（与底部 NavigationBar 一致；仅图标模式下文字被隐藏，label 仍用于无障碍朗读）。
    final label = Text(tab.label);
    switch (tab.id) {
      case 'launchpad':
        return NavigationRailDestination(
          icon: const Icon(Icons.grid_view_outlined),
          selectedIcon: const Icon(Icons.grid_view),
          label: label,
        );
      case 'discover':
        return NavigationRailDestination(
          icon: const Icon(Icons.explore_outlined),
          selectedIcon: const Icon(Icons.explore),
          label: label,
        );
      case 'coverflow':
        return NavigationRailDestination(
          icon: const Icon(Icons.album_outlined),
          selectedIcon: const Icon(Icons.album),
          label: label,
        );
      case 'library':
        return NavigationRailDestination(
          icon: const Icon(Icons.library_music_outlined),
          selectedIcon: const Icon(Icons.library_music),
          label: label,
        );
      case 'favorites':
        return NavigationRailDestination(
          icon: const Icon(Icons.favorite_outline),
          selectedIcon: const Icon(Icons.favorite),
          label: label,
        );
      case 'fm':
        return NavigationRailDestination(
          icon: const Icon(Icons.radio_outlined),
          selectedIcon: const Icon(Icons.radio),
          label: label,
        );
      case 'search':
        return NavigationRailDestination(
          icon: const Icon(Icons.search_outlined),
          selectedIcon: const Icon(Icons.search),
          label: label,
        );
      case 'charts':
        return NavigationRailDestination(
          icon: const Icon(Icons.leaderboard_outlined),
          selectedIcon: const Icon(Icons.leaderboard),
          label: label,
        );
      case 'ip':
        return NavigationRailDestination(
          icon: const Icon(Icons.edit_note_outlined),
          selectedIcon: const Icon(Icons.edit_note),
          label: label,
        );
      case 'recognition':
        return NavigationRailDestination(
          icon: const Icon(Icons.mic_none_outlined),
          selectedIcon: const Icon(Icons.mic),
          label: label,
        );
      case 'audiobook':
        return NavigationRailDestination(
          icon: const Icon(Icons.auto_stories_outlined),
          selectedIcon: const Icon(Icons.auto_stories),
          label: label,
        );
      case 'scene':
        return NavigationRailDestination(
          icon: const Icon(Icons.landscape_outlined),
          selectedIcon: const Icon(Icons.landscape),
          label: label,
        );
      case 'channel':
        return NavigationRailDestination(
          icon: const Icon(Icons.podcasts_outlined),
          selectedIcon: const Icon(Icons.podcasts),
          label: label,
        );
      case 'radio':
        return NavigationRailDestination(
          icon: const Icon(Icons.cell_tower_outlined),
          selectedIcon: const Icon(Icons.cell_tower),
          label: label,
        );
      case 'sheet':
        return NavigationRailDestination(
          icon: const Icon(Icons.queue_music_outlined),
          selectedIcon: const Icon(Icons.queue_music),
          label: label,
        );
      case 'brush':
        return NavigationRailDestination(
          icon: const Icon(Icons.swipe_outlined),
          selectedIcon: const Icon(Icons.swipe),
          label: label,
        );
      case 'listen_together':
        return NavigationRailDestination(
          icon: const Icon(Icons.groups_outlined),
          selectedIcon: const Icon(Icons.groups),
          label: label,
        );
      case 'settings':
        return NavigationRailDestination(
          icon: const Icon(Icons.settings_outlined),
          selectedIcon: const Icon(Icons.settings),
          label: label,
        );
      case 'user':
        return NavigationRailDestination(
          icon: const Icon(Icons.person_outlined),
          selectedIcon: const Icon(Icons.person),
          label: label,
        );
      default:
        return NavigationRailDestination(
          icon: const Icon(Icons.circle_outlined),
          selectedIcon: const Icon(Icons.circle),
          label: label,
        );
    }
  }

  NavigationDrawerDestination _buildDrawerDestination(TabItem tab) {
    switch (tab.id) {
      case 'launchpad':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.grid_view_outlined),
          selectedIcon: const Icon(Icons.grid_view),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'discover':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.explore_outlined),
          selectedIcon: const Icon(Icons.explore),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'coverflow':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.album_outlined),
          selectedIcon: const Icon(Icons.album),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'library':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.library_music_outlined),
          selectedIcon: const Icon(Icons.library_music),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'favorites':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.favorite_outline),
          selectedIcon: const Icon(Icons.favorite),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'fm':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.radio_outlined),
          selectedIcon: const Icon(Icons.radio),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'search':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.search_outlined),
          selectedIcon: const Icon(Icons.search),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'charts':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.leaderboard_outlined),
          selectedIcon: const Icon(Icons.leaderboard),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'ip':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.edit_note_outlined),
          selectedIcon: const Icon(Icons.edit_note),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'recognition':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.mic_none_outlined),
          selectedIcon: const Icon(Icons.mic),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'audiobook':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.auto_stories_outlined),
          selectedIcon: const Icon(Icons.auto_stories),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'scene':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.landscape_outlined),
          selectedIcon: const Icon(Icons.landscape),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'channel':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.podcasts_outlined),
          selectedIcon: const Icon(Icons.podcasts),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'radio':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.cell_tower_outlined),
          selectedIcon: const Icon(Icons.cell_tower),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'sheet':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.queue_music_outlined),
          selectedIcon: const Icon(Icons.queue_music),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'brush':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.swipe_outlined),
          selectedIcon: const Icon(Icons.swipe),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'listen_together':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.groups_outlined),
          selectedIcon: const Icon(Icons.groups),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'settings':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.settings_outlined),
          selectedIcon: const Icon(Icons.settings),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      case 'user':
        return NavigationDrawerDestination(
          icon: const Icon(Icons.person_outlined),
          selectedIcon: const Icon(Icons.person),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
      default:
        return NavigationDrawerDestination(
          icon: const Icon(Icons.circle_outlined),
          selectedIcon: const Icon(Icons.circle),
          // 公开版偏好：侧栏（NavigationRail）也不显示文字，仅图标
          label: const Text(''),
        );
    }
  }

  @override
  void initState() {
    super.initState();
    // 未登录时尝试播放联网歌曲,弹出登录提示
    context.read<PlayerProvider>().onLoginRequired = _showLoginRequiredDialog;
    // 一起听房主播放守卫：房间歌单外的曲目（本地音乐等）不允许本地起播
    context.read<PlayerProvider>().onRoomOwnerInterceptPlayback =
        _interceptRoomOwnerLocalPlayback;
    // 一起听房主播放态通告：播放器自身的暂停/恢复按钮也同步到房间
    context.read<PlayerProvider>().onPlaybackStateChangedByUser =
        _forwardPlaybackStateToRoom;
    // 一起听进度通告：对房主是上报（player_operation action=2），对成员是复同步
    context.read<PlayerProvider>().onSeekedByUser = _forwardSeekToRoom;
    // 一起听听众：房间内点播其他歌曲前的确认窗。
    // 同步判定（要不要弹）+ 异步确认（弹什么、怎么处理）分两个钩子：
    // 不需要弹的调用不能因此多出一次 await（见 PlayerProvider._roomGuestPlayGate）。
    context.read<PlayerProvider>().shouldConfirmRoomGuestPlay =
        _shouldConfirmRoomGuestPlay;
    context.read<PlayerProvider>().onRoomGuestPlayConfirm =
        _confirmRoomGuestPlay;
    // 一起听：自然播完与上一首/下一首的房间路由（听众暂停等待，房主切歌上报）
    final ltProvider = context.read<ListenTogetherProvider>();
    final playerProvider = context.read<PlayerProvider>();
    playerProvider.onRoomGuestCompletionPause = () {
      final s = ltProvider.session;
      return s != null && !s.isOwner && !s.playbackDetached;
    };
    playerProvider.onRoomOwnerCompletionSwitch = () {
      final s = ltProvider.session;
      if (s == null || !s.isOwner || s.playbackDetached) return false;
      final song = playerProvider.currentSong;
      return song == null ? false : s.ownerHandleSongCompleted(song);
    };
    playerProvider.onRoomOwnerSkip = ({required bool forward}) {
      final s = ltProvider.session;
      if (s == null || !s.isOwner || s.playbackDetached) return false;
      return s.ownerSkip(forward: forward);
    };
    playerProvider.onRoomGuestSkipBlocked = () {
      final s = ltProvider.session;
      if (s == null || s.isOwner || s.playbackDetached) return false;
      showToast('一起听中由房主控制播放');
      return true;
    };
    playerProvider.onRoomSessionActive = () {
      final s = ltProvider.session;
      return s != null && !s.playbackDetached;
    };
    playerProvider.onRoomPlayModeChanged = (mode) {
      ltProvider.session?.ownerSetPlayMode(mode);
    };
    // 定时关闭「结束后减少待机耗电」：到点（含「播完当前歌曲」收尾）复用
    // 「退出 App」序列（stopForAppExit 停播落盘 → 停本地 Rust 服务 →
    // Android 结束任务；Windows 走托盘退出握手真退整个进程，见 _exitApp）。
    playerProvider.onSleepTimerExit = _exitApp;
    // 冷启动一起听会话恢复：进程被杀后服务端会话仍在进行（其他成员还能看到
    // 自己），按服务端会话重建 RoomSession，让播放器胶囊不进页也立即回到
    // 会话态。首帧后执行（等 Provider 挂载），恢复失败静默跳过。
    // 启动自动播放串在它**之后**：一起听恢复末尾可能自己 resume()/playSong()
    // （见 ListenTogetherProvider 的恢复路径），并发会互相顶掉播放目标。
    // 默认关闭（见 SettingsRepository.getStartupAutoPlayEnabled），关着时
    // 这里对播放零参与。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(() async {
        await ltProvider.restoreCurrentSessionIfAny(
          player: playerProvider,
          account: context.read<KugouProvider>(),
        );
        if (!mounted) return;
        final result = await StartupAutoPlay.maybeAutoPlay(
          kugou: context.read<KugouProvider>(),
          player: playerProvider,
        );
        // 导航决策留在这一层：服务只负责起播，不认识 Navigator。
        // 必须等「真的起播了」再推 —— 联网源解析播放地址要 1~3s，
        // 提前推会先闪一个空播放页。
        if (!mounted || !result.started || !result.openPlayerPage) return;
        openFullPlayer(context);
      }());
    });
    // 监听应用生命周期：detached（进程被系统销毁前的最后窗口）时尝试关停本地 API 服务器
    WidgetsBinding.instance.addObserver(this);
    // 监听 shortcut 入口的 tab 切换请求（来自 main.dart 的 handleShortcut）
    shortcutTabRequest.addListener(_handleShortcutTabRequest);
    // 监听外部音频打开请求（文件管理器「用其他应用打开」）
    externalMediaRequest.addListener(_handleExternalMediaRequest);
    // 冷启动：请求可能先于 _MainLayout 挂载到达（用户协议 / 引导页期间），
    // 首帧完成后补消费一次当前值
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _handleExternalMediaRequest(),
    );
    // 监听封面流沉浸请求（长按切换 / 返回键恢复），变更时重算沉浸状态
    kCoverFlowImmersive.addListener(_onCoverFlowImmersiveChanged);
    // 桌面外壳总开关：启动时载入持久化值 + 监听运行时切换（设置页开关）。
    // 载入前默认 false（常规响应式布局），载入/切换后触发整棵子树重建。
    kDesktopModeEnabled.addListener(_onDesktopModeChanged);
    unawaited(_loadDesktopModeEnabled());
    // 桌面键鼠的「返回 / 前进」出口（Esc、Alt+←/→、鼠标侧键）：本 State 是唯一
    // 同时握着两个壳层句柄与 tab 状态的地方，全局键位层经 DesktopInputRouter
    // 问到这里（注册/注销成对，identical 校验避免新旧实例互相覆盖）。
    // 存成字段而不是直接写闭包：`_desktopBackHandler` 与注销时的比较必须是
    // 同一个函数对象（闭包每次新建，identical 不成立）。
    _desktopBackHandler = () => _dispatchBack(allowExitAtRoot: false);
    _desktopForwardHandler = _dispatchForward;
    DesktopInputRouter.backHandler = _desktopBackHandler;
    DesktopInputRouter.forwardHandler = _desktopForwardHandler;
    unawaited(_loadLiquidGlassEnabled());
    // 悬浮播放器的进度指示：宿主自己订阅。
    unawaited(_loadSecondaryPlayerProgress());
    // 二级页面（及以后）是否收起底部导航栏：本 State 的 hideNavigation 直接读它，
    // 故需监听切换后重建（与 kDesktopModeEnabled 同模式）。
    kHideNavBarOnSecondaryPages.addListener(_onHideNavBarOnSecondaryChanged);
    unawaited(_loadHideNavBarOnSecondaryPages());
    // 主界面滚动时底栏跟手收起：本 State 的 scrollCollapseEnabled 直接读它，
    // 切换后需重建（与上一条同一模式）。
    kNavBarScrollCollapseEnabled.addListener(_onNavBarScrollCollapseChanged);
    unawaited(_loadNavBarScrollCollapseEnabled());
    // 播放条下沉为胶囊：与上一条共用同一个回调（两者都只影响
    // ResponsiveScaffold 的 scrollCollapseEnabled 这一个入参）。
    kMiniPlayerScrollSinkEnabled.addListener(_onNavBarScrollCollapseChanged);
    unawaited(_loadMiniPlayerScrollSinkEnabled());
    // 封面流歌单源：启动时载入持久化值（封面流页自己订阅通知器）。
    unawaited(_loadCoverFlowSource());
    // 悬浮播放器停靠位：启动时载入持久化值；未设置过则按设备形态取默认。
    unawaited(_loadSecondaryPlayerDock());
    // 播放页进度条波浪起伏开关：启动时载入持久化值（MD3 播放页自己订阅）。
    unawaited(_loadSeekBarWaveEnabled());
    // 封面阴影强度：启动时载入持久化值（两个播放页的封面包装层自己订阅）。
    unawaited(_loadCoverShadowStrength());
    // 宽屏播放页「横屏控制面板独立页」开关：启动时载入持久化值（播放页自己订阅）。
    unawaited(_loadLandscapeDetachedControls());
    // 宽屏播放页「左右对称分栏」开关：启动时载入持久化值（播放页自己订阅）。
    unawaited(_loadSymmetricWidePane());
    // 宽屏播放页「自定义宽屏边距」滑条：启动时载入持久化值（播放页自己订阅）。
    unawaited(_loadWidePaneMarginOverride());
    // 宽屏播放页「忽略挖孔避让」开关：启动时载入持久化值（播放页自己订阅）。
    unawaited(_loadWidePaneIgnoreCutout());
    // 顶栏「胶囊按钮收缩」开关：启动时载入持久化值（顶栏尾部组件自己订阅）。
    unawaited(_loadTopBarPillCollapse());
    // 页签圆点位置开关（默认关 = 底部页签条）：启动时载入持久化值（播放页自己订阅）。
    unawaited(_loadTopBarTabDots());
    // 监听词幕连接失败（原生侧多次重试后 connect_failed）→ 弹窗提示
    LyriconProviderService.instance.addListener(_onLyriconStateChanged);
    // 冷启动前若已连接失败（如后台唤醒时），进入主页后立即补弹一次
    if (LyriconProviderService.instance.connectFailed) {
      _lyriconFailDialogShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _showLyriconConnectFailedDialog();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 向全局预测性返回协调器注册本布局的只读目标解析器。
    final coordinator = BackCoordinatorScope.maybeOf(context);
    if (!identical(coordinator, _predictiveBackCoordinator)) {
      _predictiveBackCoordinator?.clearResolver(_backIntentResolver);
      _predictiveBackCoordinator = coordinator;
      coordinator?.setResolver(_backIntentResolver);
    }
  }

  @override
  void dispose() {
    _predictiveBackCoordinator?.clearResolver(_backIntentResolver);
    _predictiveBackCoordinator = null;
    // 桌面返回/前进出口成对注销：只清自己那一份（identical 校验），避免热重载或
    // 重建顺序上把新 State 注册的回调误清空。
    if (identical(DesktopInputRouter.backHandler, _desktopBackHandler)) {
      DesktopInputRouter.backHandler = null;
    }
    if (identical(DesktopInputRouter.forwardHandler, _desktopForwardHandler)) {
      DesktopInputRouter.forwardHandler = null;
    }
    LyriconProviderService.instance.removeListener(_onLyriconStateChanged);
    kCoverFlowImmersive.removeListener(_onCoverFlowImmersiveChanged);
    kDesktopModeEnabled.removeListener(_onDesktopModeChanged);
    kHideNavBarOnSecondaryPages.removeListener(
      _onHideNavBarOnSecondaryChanged,
    );
    kNavBarScrollCollapseEnabled.removeListener(
      _onNavBarScrollCollapseChanged,
    );
    kMiniPlayerScrollSinkEnabled.removeListener(
      _onNavBarScrollCollapseChanged,
    );
    shortcutTabRequest.removeListener(_handleShortcutTabRequest);
    externalMediaRequest.removeListener(_handleExternalMediaRequest);
    WidgetsBinding.instance.removeObserver(this);
    // 若 App 销毁时仍处于封面流沉浸，恢复系统栏（edgeToEdge，与主界面一致）
    if (_immersiveSynced) {
      _immersiveSynced = false;
      kCoverFlowImmersiveActive.value = false;
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      );
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  /// 封面流沉浸请求变化（长按 / 返回键）→ 重算实际沉浸状态。
  void _onCoverFlowImmersiveChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// 启动时从持久化载入桌面外壳开关，写入全局 [kDesktopModeEnabled]。
  Future<void> _loadDesktopModeEnabled() async {
    final enabled = await SettingsRepository().getDesktopModeEnabled();
    if (!mounted) return;
    // 仅在与当前值不同时赋值，避免无谓通知；赋值会触发 _onDesktopModeChanged。
    if (kDesktopModeEnabled.value != enabled) {
      kDesktopModeEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入液态玻璃总开关、档位与自定义覆盖，写入全局 notifier。
  ///
  /// Android 手机版与 Windows 桌面版读取（TV 不支持玻璃，不显示设置项）。
  /// 玻璃开关会改变 `MaterialApp.builder` 外层包装，赋值即触发重建。
  /// 写入顺序固定：档位 → 自定义覆盖 → 总开关 —— 开启那一帧的重建就带着
  /// 用户上次的档位与参数，不会先按默认画一帧再跳。
  Future<void> _loadLiquidGlassEnabled() async {
    if (!kLiquidGlassSupported) return;
    final repo = SettingsRepository();
    final enabled = await repo.getLiquidGlassEnabled();
    final tier = parseGlassTier(await repo.getLiquidGlassQuality());
    final overrides =
        GlassStyleOverrides.decode(await repo.getLiquidGlassStyleOverrides());
    if (!mounted) return;
    if (kGlassTier.value != tier) {
      kGlassTier.value = tier;
    }
    if (kGlassStyleOverrides.value != overrides) {
      kGlassStyleOverrides.value = overrides;
    }
    if (kLiquidGlassEnabled.value != enabled) setLiquidGlassEnabled(enabled);
  }

  /// 启动时从持久化载入进度指示开关，写入全局 [kSecondaryPlayerProgressEnabled]
  /// （宿主自己订阅，无需本 State 监听）。
  Future<void> _loadSecondaryPlayerProgress() async {
    final enabled = await SettingsRepository().getSecondaryPlayerProgress();
    if (!mounted) return;
    if (kSecondaryPlayerProgressEnabled.value != enabled) {
      kSecondaryPlayerProgressEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入进度条波浪开关，写入全局 [kSeekBarWaveEnabled]
  /// （MD3 播放页的 ListenableBuilder 自己订阅，无需本 State 监听）。
  Future<void> _loadSeekBarWaveEnabled() async {
    final enabled = await SettingsRepository().getSeekBarWaveEnabled();
    if (!mounted) return;
    if (kSeekBarWaveEnabled.value != enabled) {
      kSeekBarWaveEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入封面阴影强度，写入全局 [kCoverShadowIntensity]
  /// （两个播放页的封面包装层自己订阅，无需本 State 监听）。
  Future<void> _loadCoverShadowStrength() async {
    final intensity = await SettingsRepository().getCoverShadowStrength();
    if (!mounted) return;
    if (kCoverShadowIntensity.value != intensity) {
      kCoverShadowIntensity.value = intensity;
    }
  }

  /// 启动时从持久化载入宽屏「横屏控制面板独立页」开关，写入全局
  /// [kLandscapeDetachedControlsEnabled]
  /// （两个 full_player 的 _syncTabLayout 监听它，无需本 State 监听）。
  Future<void> _loadLandscapeDetachedControls() async {
    final enabled = await SettingsRepository().getLandscapeDetachedControls();
    if (!mounted) return;
    if (kLandscapeDetachedControlsEnabled.value != enabled) {
      kLandscapeDetachedControlsEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入宽屏「左右对称分栏」开关，写入全局
  /// [kSymmetricWidePaneEnabled]
  /// （两个 full_player 的 initState 监听它，无需本 State 监听）。
  Future<void> _loadSymmetricWidePane() async {
    final enabled = await SettingsRepository().getSymmetricWidePane();
    if (!mounted) return;
    if (kSymmetricWidePaneEnabled.value != enabled) {
      kSymmetricWidePaneEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入宽屏「自定义宽屏边距」覆盖值（dp），写入全局
  /// [kWidePaneMarginOverride]
  /// （两个 full_player 的 initState 监听它，无需本 State 监听）。
  /// null（未设置/越界）= 自动口径，不写 notifier，保持初值即可。
  Future<void> _loadWidePaneMarginOverride() async {
    final margin = await SettingsRepository().getWidePaneMargin();
    if (!mounted) return;
    if (kWidePaneMarginOverride.value != margin) {
      kWidePaneMarginOverride.value = margin;
    }
  }

  /// 启动时从持久化载入宽屏「忽略挖孔避让」开关，写入全局
  /// [kWidePaneIgnoreCutoutEnabled]
  /// （两个 full_player 的 initState 监听它，无需本 State 监听）。
  Future<void> _loadWidePaneIgnoreCutout() async {
    final enabled = await SettingsRepository().getWidePaneIgnoreCutout();
    if (!mounted) return;
    if (kWidePaneIgnoreCutoutEnabled.value != enabled) {
      kWidePaneIgnoreCutoutEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入顶栏「胶囊按钮收缩」开关，写入全局
  /// [kTopBarPillCollapseEnabled]（顶栏尾部组件订阅它，无需本 State 监听）。
  Future<void> _loadTopBarPillCollapse() async {
    final enabled = await SettingsRepository().getTopBarPillCollapse();
    if (!mounted) return;
    if (kTopBarPillCollapseEnabled.value != enabled) {
      kTopBarPillCollapseEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入「顶栏页签圆点」开关，写入全局 [kTopBarTabDotsEnabled]
  /// （播放页的顶栏与底部控制列各自订阅它，无需本 State 监听）。
  Future<void> _loadTopBarTabDots() async {
    final enabled = await SettingsRepository().getTopBarTabDots();
    if (!mounted) return;
    if (kTopBarTabDotsEnabled.value != enabled) {
      kTopBarTabDotsEnabled.value = enabled;
    }
  }

  /// 启动时从持久化载入「二级页面是否收起底部导航栏」，写入全局
  /// [kHideNavBarOnSecondaryPages]（默认 true = 隐藏）。
  Future<void> _loadHideNavBarOnSecondaryPages() async {
    final hide = await SettingsRepository().getHideNavBarOnSecondaryPages();
    if (!mounted) return;
    if (kHideNavBarOnSecondaryPages.value != hide) {
      kHideNavBarOnSecondaryPages.value = hide;
    }
  }

  void _onHideNavBarOnSecondaryChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// 启动时从持久化载入「滚动时底栏跟手收起」，写入全局
  /// [kNavBarScrollCollapseEnabled]（默认开启；液态玻璃下默认关闭）。
  Future<void> _loadNavBarScrollCollapseEnabled() async {
    final enabled =
        await SettingsRepository().getNavBarScrollCollapseEnabled();
    if (!mounted) return;
    if (kNavBarScrollCollapseEnabled.value != enabled) {
      kNavBarScrollCollapseEnabled.value = enabled;
    }
  }

  void _onNavBarScrollCollapseChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// 启动时从持久化载入「滚动时播放条下沉为胶囊」，写入全局
  /// [kMiniPlayerScrollSinkEnabled]（默认 true = 开启）。
  ///
  /// **互斥收敛**：与 [kNavBarScrollCollapseEnabled] 不会同时为真。两者都为真只
  /// 可能来自旧版本遗留的「滚动时收起导航栏」，此时尊重用户显式选择 —— 保留旧
  /// 开关、把本项置 false（与 main.dart 冷启动播种同一口径）。
  ///
  /// 两个开关各自异步载入，这里**直接重读旧开关的持久化值**而不是读全局 notifier
  /// 的当下值 —— 两个 `unawaited` 载入没有先后保证，读 notifier 会撞竞态。
  Future<void> _loadMiniPlayerScrollSinkEnabled() async {
    final SettingsRepository repo = SettingsRepository();
    final bool navCollapse = await repo.getNavBarScrollCollapseEnabled();
    final bool enabled = await repo.getMiniPlayerScrollSinkEnabled();
    if (!mounted) return;
    final bool effective = navCollapse ? false : enabled;
    if (kMiniPlayerScrollSinkEnabled.value != effective) {
      kMiniPlayerScrollSinkEnabled.value = effective;
    }
  }

  /// 启动时从持久化载入封面流歌单源，写入全局 [kCoverFlowSource]。
  ///
  /// 无需监听运行时变更：CoverFlowPage 自己 addListener 订听通知器，
  /// 设置页切换后封面流页即时响应，不依赖本 State。
  Future<void> _loadCoverFlowSource() async {
    final raw = await SettingsRepository().getCoverFlowSourceRaw();
    final source = CoverFlowSource.tryParse(raw);
    if (kCoverFlowSource.value != source) {
      kCoverFlowSource.value = source;
    }
  }

  /// 启动时载入悬浮播放器停靠位；未持久化过则按设备形态取默认
  /// （手机 center、Pad right，与产品约定一致）。
  Future<void> _loadSecondaryPlayerDock() async {
    final raw = await SettingsRepository().getSecondaryPlayerDockRaw();
    if (!mounted) return;
    final side = SecondaryPlayerDockSide.tryParse(raw) ??
        (isPadLayout(context)
            ? SecondaryPlayerDockSide.right
            : SecondaryPlayerDockSide.center);
    if (kSecondaryPlayerDock.value != side) {
      kSecondaryPlayerDock.value = side;
    }
  }

  /// 桌面外壳开关变化（启动载入 / 设置页切换）→ 重建整棵子树，
  /// 让 [isDesktopLayout] 分支（外壳选择、双栏导航、探索列数等）随之切换。
  void _onDesktopModeChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// 处理 shortcut 入口的 tab 切换请求。
  /// 按 tab id 解析实际索引（tab 可排序/隐藏）：
  /// - tab 可见：切主 tab；
  /// - tab 被隐藏：以二级页面路由打开（与 LaunchPad 隐藏 tab 点击行为一致）。
  void _handleShortcutTabRequest() {
    final tabId = shortcutTabRequest.value;
    if (tabId == null || tabId.isEmpty) return;
    shortcutTabRequest.value = null;
    final tabConfig = context.read<TabConfigProvider>();
    if (tabConfig.visibleIndexOf(tabId) >= 0) {
      _switchToTab(tabId);
    } else {
      _openTabAsPage(tabId);
    }
  }

  /// 消费文件管理器「用其他应用打开」的音频请求：
  /// 校验文件 → 等引擎就绪 → 读元数据构建 Song → 播放 → push 播放器页。
  Future<void> _handleExternalMediaRequest() async {
    final request = externalMediaRequest.value;
    if (request == null) return;
    externalMediaRequest.value = null;
    debugPrint('[ExtMedia] 消费请求: ${request.path}');

    final service = ExternalMediaIntentService.instance;
    if (!service.isPathReadable(request.path)) {
      debugPrint('[ExtMedia] 文件不可读: ${request.path}');
      showToast('无法播放：文件不存在或不可访问');
      return;
    }

    final player = context.read<PlayerProvider>();
    // 音频引擎异步初始化（冷启动早期可能未就绪），必须先等待，
    // 否则 playSong 会因 _audioService 为 null 静默跳过实际播放
    debugPrint('[ExtMedia] 等待 audioReady...');
    await player.audioReady;
    if (!mounted) {
      debugPrint('[ExtMedia] audioReady 后已 unmounted');
      return;
    }
    debugPrint('[ExtMedia] audioReady 完成');

    final meta = await service.readMetadata(request.path);
    if (!mounted) {
      debugPrint('[ExtMedia] readMetadata 后已 unmounted');
      return;
    }
    final song = service.buildSong(request, meta);
    debugPrint('[ExtMedia] 播放: ${song.title}');

    // 一起听房主：从文件管理器打开的本机文件无法加入房间歌单，明确拒绝，
    // 避免推起播放器页却处于「本地在响、成员跟不了」的半同步状态
    if (_interceptRoomOwnerLocalPlayback(song)) {
      debugPrint('[ExtMedia] 房主房间内拒绝播放本地文件');
      return;
    }

    // fire-and-forget：冷启动早期 playSong 的 Future 可能长时间不完成，
    // 若 await 会导致后续 push 播放器页被永久阻塞。
    unawaited(player.playSong(song));
    if (!mounted) {
      return;
    }

    // 播放器页已在栈顶（如播放页开着时再次外部打开另一首歌）则只切歌不重复 push
    openFullPlayer(context);
  }

  /// LaunchPad 导航：切换到指定 tab（仅对已可见的 tab 生效）。
  /// 与 onDestinationSelected 相同的守卫：FullPlayer 在栈顶时忽略。
  void _switchToTab(String tabId) {
    if (isFullPlayerOnTop) return;
    final index = context.read<TabConfigProvider>().visibleIndexOf(tabId);
    if (index < 0) return;
    setState(() {
      _selectedIndex = index;
    });
  }

  /// LaunchPad 长按启用：先启用隐藏的 tab，再切换到该 tab。
  /// 与 [toggleTabVisibility] 的差异：这是 LaunchPad 专属入口，
  /// 隐藏 tab 只有在 LaunchPad 中长按才会被启用（点击不启用）。
  void _enableAndSwitchToTab(String tabId) {
    if (isFullPlayerOnTop) return;
    final tabConfig = context.read<TabConfigProvider>();
    if (tabConfig.hiddenTabs.contains(tabId)) {
      // toggleTabVisibility 内部先同步更新 hiddenTabs 再异步持久化，
      // 调用返回后 visibleIndexOf 即可拿到正确索引，无需等待
      // ignore: discarded_futures
      tabConfig.toggleTabVisibility(tabId);
    }
    _switchToTab(tabId);
  }

  /// LaunchPad 长按取消固定：把已固定的 tab toggle 回隐藏态。
  /// 不切换 tab——取消固定后仍留在当前页面，该 tab 从底栏消失。
  void _unpinTab(String tabId) {
    if (isFullPlayerOnTop) return;
    final tabConfig = context.read<TabConfigProvider>();
    if (!tabConfig.hiddenTabs.contains(tabId)) {
      // ignore: discarded_futures
      tabConfig.toggleTabVisibility(tabId);
    }
  }

  /// LaunchPad 点击隐藏 tab：以二级页面路由打开对应功能页（不切换主 tab）。
  /// 推到当前 tab 的中央栈（内层 Navigator），深度观察者上报二级态 → 底栏播放
  /// 收起动画；壳层不在（桌面布局 / 首帧前）时回退根 Navigator 直接覆盖。
  void _openTabAsPage(String tabId) {
    final pushed = _responsiveShellKey.currentState
        ?.pushCurrentTabRoute<void>((_) => _pageForTabAsRoute(tabId));
    if (pushed != null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => _pageForTabAsRoute(tabId)),
    );
  }

  /// tabId → 可作为二级路由打开的页面（复用主 tab 页面，去掉主 tab 专属参数）。
  ///
  /// 二级路由页统一挂悬浮播放器（[SecondaryMiniPlayerHost]）：
  /// - 二级路由（`route.isFirst == false`）→ 宿主渲染悬浮播放栏；
  /// - 页面若自身已包 [SecondaryMiniPlayerHost]（如 DiscoverPage / ChartsPage），
  ///   内层宿主检测到外层作用域后自动退化透传，不会双份；
  /// - 设置页除外：不挂播放栏，保持纯设置界面。
  ///
  /// 一级 tab 形态由 [_MainLayout] 底部常驻 [MiniPlayer] 承载（见 [_buildBody]）；
  /// 悬浮 vs 常驻的判定复用标题对齐同一路由栈判据（见
  /// `page_title_alignment.dart` 的 `isSecondaryRoutePage`）。
  Widget _pageForTabAsRoute(String tabId) {
    final Widget page;
    switch (tabId) {
      case 'discover':
        page = const DiscoverPage();
        break;
      case 'coverflow':
        page = CoverFlowPage(
          onBack: () => unawaited(_dispatchBack(allowExitAtRoot: false)),
        );
        break;
      case 'library':
        page = const LibraryPage();
        break;
      case 'favorites':
        page = const FavoritesPage();
        break;
      case 'fm':
        page = const PersonalFmPage();
        break;
      case 'search':
        page = const SearchPage();
        break;
      case 'charts':
        page = const ChartsPage();
        break;
      case 'ip':
        page = const IpPage();
        break;
      case 'recognition':
        page = const SongRecognitionPage();
        break;
      case 'audiobook':
        page = const AudiobookPage();
        break;
      case 'scene':
        page = const ScenePage();
        break;
      case 'channel':
        page = const ChannelPage();
        break;
      case 'radio':
        page = const RadioPage();
        break;
      case 'sheet':
        page = const SheetSquarePage();
        break;
      case 'brush':
        page = const BrushPage();
        break;
      case 'listen_together':
        page = const ListenTogetherPage();
        break;
      case 'settings':
        page = const SettingsPage();
        break;
      default:
        page = const SizedBox.shrink();
    }
    // 设置页不挂播放栏，其余二级路由页统一挂悬浮播放器宿主。
    if (tabId == 'settings') {
      // 播放器挂在壳层，本路由盖不住 —— 包装置位后由宿主让它沉到屏幕外。
      return ResidentBarSuppressor(child: page);
    }
    // tabId 照传：push 出来的路由 `isFirst == false`，宿主按标题对齐判据仍归为
    // 二级页面（可收缩），传值只为让两处口径同源、便于日志对照。
    final hosted = SecondaryMiniPlayerHost(tabId: tabId, child: page);
    // LaunchPad「打开为页面」/快捷方式不经 tab 壳层：双栏白名单页自带双栏壳，
    // 详情入口（openDetail）才有作用域可分派进右栏；非白名单页保持整屏页面。
    if (kTwoPaneTabs.contains(tabId)) {
      return TwoPanePage(child: hosted);
    }
    return hosted;
  }

  /// 词幕连接失败（原生侧重试耗尽 → connect_failed）回调：弹窗提示用户。
  /// 只在失败标记置位时触发一次，弹窗期间忽略重复事件。
  void _onLyriconStateChanged() {
    if (!LyriconProviderService.instance.connectFailed) return;
    if (_lyriconFailDialogShown) return;
    _lyriconFailDialogShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showLyriconConnectFailedDialog();
    });
  }

  /// 词幕连接失败提示弹窗（用根 Navigator 的 context，任何页面都能弹出）。
  Future<void> _showLyriconConnectFailedDialog() async {
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null) {
      _lyriconFailDialogShown = false;
      return;
    }
    await showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('词幕连接失败'),
        content: const Text('多次尝试连接词幕服务失败，请确认已开启词幕（Lyricon），检查设备上的词幕服务是否正常运行后重试。'),
        actions: [
          TextButton(
            onPressed: () {
              LyriconProviderService.instance.connectFailed = false;
              Navigator.of(dialogCtx).pop();
            },
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              // 重新启用触发原生侧重新注册，重试逻辑在原生端（AudioPlaybackService）
              // ignore: discarded_futures
              LyriconProviderService.instance.setEnabled(true);
            },
            child: const Text('重试'),
          ),
        ],
      ),
    );
    _lyriconFailDialogShown = false;
  }

  /// 一起听听众：起播前是否需要弹确认窗（同步判定）。
  ///
  /// 判定口径见 `shouldPromptGuestPlay`：不在房间/房主/房间自己的跟随装载/
  /// 本地文件一律 false。**保持同步**——它运行在播放器起播链路的最前面。
  bool _shouldConfirmRoomGuestPlay(Song song) {
    final session = context.read<ListenTogetherProvider>().session;
    if (session == null) return false;
    return shouldPromptGuestPlay(
      inRoom: !session.closed,
      isOwner: session.isOwner,
      isTakeoverTarget: session.isRoomTakeoverTarget(song),
      canOrder: canOrderSongIntoRoom(song),
    );
  }

  /// 一起听听众：起播确认窗。返回 true 表示允许继续起播。
  ///
  /// - 脱离房间播放 → 置脱离标记（幂等）后放行，由调用方正常起播；
  /// - 申请点歌 → 发起点歌请求，并**放弃本次本地播放**（房间继续播原曲）；
  /// - 取消 → 放弃本次本地播放，房间与播放器现状不变。
  ///
  /// 用全局 [appNavigatorKey] 取 context，任何页面都能弹（与词幕失败弹窗同款）。
  Future<bool> _confirmRoomGuestPlay(Song song) async {
    final session = context.read<ListenTogetherProvider>().session;
    // 同步判定到弹窗之间房间可能已解散/已换会话：这里再兜一次
    if (session == null || session.closed || session.isOwner) return true;
    if (_roomGuestPlayDialogOpen) return true;
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null) return true;
    _roomGuestPlayDialogOpen = true;
    final GuestPlayChoice choice;
    try {
      choice = await showGuestPlayConfirmDialog(
        context: ctx,
        song: song,
        roomName: session.roomName,
        alreadyDetached: session.playbackDetached,
      );
    } finally {
      _roomGuestPlayDialogOpen = false;
    }
    switch (choice) {
      case GuestPlayChoice.detachAndPlay:
        // 幂等：已脱离时重复置位无副作用
        session.detachIfPlayingOutside(song);
        return true;
      case GuestPlayChoice.orderSong:
        try {
          await session.orderSong(RoomSong.fromSong(song));
        } catch (_) {
          // orderSong 内部已 toast「点歌失败」并 rethrow；此处吞掉避免未捕获异常
        }
        return false;
      case GuestPlayChoice.dismissed:
        return false;
    }
  }

  /// 一起听房主播放守卫：返回 true 表示已拦截，调用方不得起播。
  ///
  /// 房主在房间里是播放权威，每次起播都会上报服务端让成员跟随；房间歌单外
  /// 的曲目（本地文件没有可上报的上游 hash）若照播，只有房主本地在响，
  /// 成员会跟着拿到无法解析的曲目。这里统一拦截并给出可操作的提示。
  ///
  /// 房主在房间歌单里点播同曲时顺带转发为切歌（成员跟随），并同时拦下
  /// 调用方自身的播放，避免房间会话与调用方把同一首播放两遍。
  bool _interceptRoomOwnerLocalPlayback(Song song) {
    final session = context.read<ListenTogetherProvider>().session;
    // 听众在房间外点播其他音乐 → 进入脱离态（不拦截播放，只停止房间接管）
    if (session != null && !session.isOwner) {
      session.detachIfPlayingOutside(song);
      return false;
    }
    if (session == null || !session.isOwner) return false;
    // 房间会话自己的接管起播（ownerSwitchSong→_playRoomSong→playSong）也会
    // 进入守卫：歌单内必命中 handledByRoom，若再路由回 ownerPlaySong→
    // ownerSwitchSong 会无限递归（切歌→守卫→切歌→…）且外层 playSong 永远
    // 被拦下 → 永不起播。接管窗口内直接放行，上报由房间会话自己完成。
    if (session.isRoomTakeoverPlaybackActive) return false;
    switch (session.ownerPlaySong(song)) {
      case OwnerPlayRejection.handledByRoom:
        // 已由房间会话切歌并上报，调用方必须停手
        return true;
      case OwnerPlayRejection.noRoom:
        // 会话已失效：放行普通播放
        return false;
      case OwnerPlayRejection.notInRoom:
        showToast('房间里只能播放房间歌单中的在线歌曲，请先在「歌单」中点歌或切歌', long: true);
        return true;
    }
  }

  /// 一起听：把本地播放态变化转报房间。
  ///
  /// 房主的播放态变化上报服务端让成员跟随；听众的暂停/恢复则置上/清除
  /// 本机暂停豁免标记。房间自身的远端纠偏已被
  /// [PlayerProvider.suppressPlaybackNotify] 挡在门外，
  /// 所以这里收到的都是真实的用户操作。
  void _forwardPlaybackStateToRoom(bool playing) {
    final session = context.read<ListenTogetherProvider>().session;
    if (session == null) return;
    // 听众：播放器任意入口（迷你/全屏播放器、耳机、通知栏）的暂停/恢复都是
    // 「本机暂停意图」——暂停置豁免标记（轮询不再自动拉回播放），恢复清除标记
    // 并立即强制同步追上房间进度。远端纠偏引发的播放态变化已被
    // PlayerProvider.suppressPlaybackNotify 挡住，不会走到这里，无回声风险。
    if (!session.isOwner) {
      if (playing) {
        unawaited(session.guestResume());
      } else {
        session.guestPause();
      }
      return;
    }
    session.ownerSetPlaying(playing);
  }

  /// 一起听：把用户拖动进度转交给房间。
  ///
  /// 房主上报 action=2 让成员跟随；听众拖动 = 显式偏离房间进度 → 进入
  /// 脱离态（本地从拖动位置自由播放，远端不再接管），恢复跟随走房间页
  /// 中央按钮 / 广场横幅的 resumeRoomPlayback。
  void _forwardSeekToRoom(int positionMs) {
    final session = context.read<ListenTogetherProvider>().session;
    debugPrint('[ListenTogether] 用户 seek 通告: ${positionMs}ms '
        'session=${session == null ? "null" : (session.isOwner ? "房主" : (session.playbackDetached ? "已脱离" : "跟随中"))}');
    if (session == null) return;
    if (session.isOwner) {
      session.ownerSeek(positionMs);
    } else {
      session.detachBySeek();
    }
  }

  void _showLoginRequiredDialog() {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('请先登录'),
        content: const Text('播放音乐需要登录账号,是否前往登录?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(
                context,
                rootNavigator: true,
              ).push(MaterialPageRoute(builder: (_) => const LoginPage()));
            },
            child: const Text('去登录'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabConfig = context.watch<TabConfigProvider>();
    final visibleTabs = tabConfig.visibleTabs;
    // 车机侧边面板横跨全高，主界面若被压到 600dp 以下会从横屏 rail 退化成
    // 带底部导航栏的 compact 布局；页面按整屏高度布局的底部就被底栏槽位遮住。
    // 只在横屏 + 侧边面板（非底部布局）时让形态判定回到整屏宽度。
    final carMode = context.watch<CarModeProvider>();
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final keepLandscapeRail =
        carMode.active && !carMode.useBottomLayout && isLandscape;
    // 窄 rail 只服务手机横屏；Windows/Pad/车机与 TV 保持原尺寸。Pad 判定
    // 包含用户手动指定，车机则同时覆盖自动识别，避免大屏被宽度误判为手机。
    final deviceType = context.select<DeviceProvider, DeviceType>(
      (provider) => provider.deviceType,
    );
    final railWidthAdjustment = context.select<ThemeProvider, double>(
      (provider) => provider.railWidthAdjustment,
    );
    final compactPhoneRail = shouldUseCompactPhoneRail(
      isAndroid: isAndroidPlatform,
      isTv: kTvBuild,
      isLandscape: isLandscape,
      isPad: isPadLayout(context),
      deviceType: deviceType,
      carModeActive: carMode.active,
    );

    // 安全守卫：如果当前选中索引超出可见 tab 范围，重置到最后一个
    if (_selectedIndex >= visibleTabs.length) {
      _selectedIndex = visibleTabs.length - 1;
      if (_selectedIndex < 0) _selectedIndex = 0;
    }

    // 动态生成导航目标
    final destinations = <NavigationDestination>[];
    for (var i = 0; i < visibleTabs.length; i++) {
      destinations.add(_buildDestination(visibleTabs[i], i));
    }
    final railDestinations = visibleTabs.map(_buildRailDestination).toList();
    final drawerDestinations = visibleTabs
        .map(_buildDrawerDestination)
        .toList();

    // 封面流页横屏沉浸：由「当前 tab + 方向 + 用户长按请求」统一判定。
    // 横屏默认显示 tab 栏，用户长按封面流页面进入沉浸（隐藏 tab 栏），
    // 沉浸中按返回键恢复。判定与页面生命周期无关，
    // 保证「在封面流页内竖屏→横屏旋转」也能正确进入/退出沉浸。
    final safeIndex = _selectedIndex.clamp(0, visibleTabs.length - 1);
    final currentTab = visibleTabs[safeIndex];
    final immersive =
        currentTab.id == 'coverflow' &&
        MediaQuery.orientationOf(context) == Orientation.landscape &&
        kCoverFlowImmersive.value;
    _syncImmersiveMode(immersive);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 发现页由首个区块/终态单独发信号；其余一级页首帧绘制后即可挂载玻璃。
      if (currentTab.id != 'discover') {
        markWindowsGlassFirstScreenReady();
      }
    });

    // 一级页面返回：App 内还有东西可退时走 [_dispatchBack]
    // （拖拽展开层 → 当前 Tab 的壳层栈 → 封面流沉浸退出 → 回首页）；
    // 停在首页且无内容可退时交给系统，由系统绘制返回桌面的动画。
    // 桌面键盘 Esc / 鼠标侧键经 DesktopInputRouter 进入同一链路，到根即停。
    return SystemBackScope(
      canSystemHandleBack: _canSystemHandleBack,
      refreshListenable: playerDragActive,
      onBack: () => unawaited(_dispatchBack(allowExitAtRoot: true)),
      child: AbsorbPointer(
        absorbing: _isExiting,
          child: isDesktopLayout(context)
              ? DesktopShell(
                  key: _desktopShellKey,
                  visibleTabs: visibleTabs,
                  selectedIndex: _selectedIndex,
                  railDestinations: railDestinations,
                  pageBuilder: _buildPageForTab,
                  header: const SizedBox.shrink(),
                  onDestinationSelected: (index) {
                    if (isFullPlayerOnTop) return;
                    setState(() {
                      _selectedIndex = index;
                    });
                  },
                )
              : kTvBuild
              // tv: TV 版主壳层——顶部双层导航（见 tv_shell.dart）。沉浸
              // （封面流横屏全屏）时整条顶栏让位；二级页面不再收起顶栏
              // （MiniPlayer 在顶栏，收起会丢掉当前播放信息）。
              ? TvMainShell(
                  visibleTabs: visibleTabs,
                  selectedIndex: _selectedIndex,
                  railDestinations: railDestinations,
                  onDestinationSelected: (index) {
                    if (isFullPlayerOnTop) return;
                    setState(() {
                      _selectedIndex = index;
                    });
                  },
                  shellKey: _responsiveShellKey,
                  body: _buildBody(context, visibleTabs, immersive),
                  hidden: immersive,
                )
              : ResponsiveScaffold(
                  destinations: destinations,
                  railDestinations: railDestinations,
                  drawerDestinations: drawerDestinations,
                  selectedIndex: _selectedIndex,
                  onDestinationSelected: (index) {
                    // 守卫：FullPlayer 在栈顶时（展开进度 > 0.5），忽略 tab 切换，
                    // 避免与 FullPlayer 动画叠加导致状态混乱。
                    if (isFullPlayerOnTop) {
                      return;
                    }
                    setState(() {
                      _selectedIndex = index;
                    });
                  },
                  // 沉浸（封面流横屏）恒收起；停在二级页面（及以后）时按设置项决定
                  // （「二级页面隐藏菜单底栏」，默认隐藏）。二级判定由 ResponsiveShell
                  // 根据路由栈及详情面板上报；侧栏同样
                  // 在二级页面收起，只是不受该设置影响（设置只管竖屏底栏）。
                  hideNavigation:
                      immersive ||
                      (_secondaryPageOnTop &&
                          kHideNavBarOnSecondaryPages.value),
                  hideRailNavigation: immersive || _secondaryPageOnTop,
                  // 手機直向：底欄放在一級頁裡，由二級頁直接蓋住。
                  secondaryCover: immersive ? null : kSecondaryCoverProgress,
                  // 主界面纵向滚动时底栏跟手收起（默认关）。开关切换后需重建，
                  // 故与 kHideNavBarOnSecondaryPages 同一模式挂监听。
                  // 旧开关任何形态都生效；「播放条下沉」只在液态玻璃下生效
                  // （非玻璃的常驻条不参与），两者互斥、区别只在胶囊是否跟着沉。
                  //
                  // **二级页面不参与**：滚动收起是为「一级页面内容优先」设计的，
                  // 二级页要么已经因路由转场把底栏收起（默认），要么按设置保留
                  // 底栏 —— 无论哪种，都不该再叠一层「上划把 Dock 和胶囊一起推走」
                  // （用户 2026-12-11：二级页面不需要播放条下沉为胶囊）。判据用
                  // [_secondaryPageOnTop]（路由深度，与「是否隐藏底栏」设置无关），
                  // 二级页稳定后即关掉；返回一级页时它翻转、滚动收起恢复。
                  scrollCollapseEnabled:
                      (!_secondaryPageOnTop ||
                          // 二級頁也留著底欄時，同樣可以滑走。
                          (!kHideNavBarOnSecondaryPages.value &&
                              !kLiquidGlassEnabled.value)) &&
                      (kNavBarScrollCollapseEnabled.value ||
                          (kLiquidGlassSupported &&
                              kLiquidGlassEnabled.value &&
                              kMiniPlayerScrollSinkEnabled.value)),
                  useFullWidthForBreakpoint: keepLandscapeRail,
                  compactPhoneRail: compactPhoneRail,
                  railWidthAdjustment: railWidthAdjustment,
                  // 车机模式隐藏了 MiniPlayer，rail 布局必须自己让出底部
                  // 系统 Taskbar（平板横屏）的 inset，否则列表底部被盖住。
                  reserveBottomInRail: keepLandscapeRail,
                  // 玻璃宽屏同排：Dock 要让出左侧一段给悬浮胶囊，先告诉壳层
                  // 「此刻到底有没有胶囊」（无歌 / 车机 / 悬浮开关关 → 没有，
                  // Dock 独占一行居中，不留半行空白）。见 glass_wide_row.dart。
                  glassWideRowCapsulePresent: _glassRowCapsulePresent(immersive),
                  body: _buildBody(context, visibleTabs, immersive),
                ),
      ),
    );
  }

  /// 首页上已没有任何内容可退，返回可交给系统（与 [_dispatchBack] 顺序对齐）。
  ///
  /// 只在 Android 手机/平板成立：TV 根级返回要弹退出确认，其余平台没有系统返回。
  bool _canSystemHandleBack() {
    if (defaultTargetPlatform != TargetPlatform.android || kTvBuild) {
      return false;
    }
    if (_selectedIndex != 0 || playerDragActive.value) return false;
    if (_immersiveActive(context.read<TabConfigProvider>().visibleTabs)) {
      return false;
    }
    bool blocks(NavigatorState? nav, Route<dynamic>? top) =>
        nav != null &&
        (nav.canPop() || top?.popDisposition == RoutePopDisposition.doNotPop);
    if (isDesktopLayout(context)) {
      final shell = _desktopShellKey.currentState;
      return shell != null &&
          !blocks(shell.activeDetailNavigator, shell.activeDetailTopRoute) &&
          !blocks(shell.activeCentralNavigator, shell.activeCentralTopRoute);
    }
    final shell = _responsiveShellKey.currentState;
    return shell != null &&
        !blocks(shell.activeTabNavigator, shell.activeTabTopRoute) &&
        !blocks(shell.activeDetailNavigator, shell.activeDetailTopRoute);
  }

  /// 封面流横屏沉浸：同步「实际生效」标志并设置系统栏沉浸模式。
  /// [immersive] 已由调用方按「tab + 方向 + 用户请求」算好；
  /// 状态变化时调用，非沉浸时恢复默认系统栏。
  /// 置位 [kCoverFlowImmersiveActive] 会顺带触发常驻条的收起 listener
  /// （见 [_syncMiniPlayerHide]），与底栏 `hideNavigation` 用的是同一个 `immersive`。
  void _syncImmersiveMode(bool immersive) {
    if (_immersiveSynced == immersive) return;
    _immersiveSynced = immersive;
    kCoverFlowImmersiveActive.value = immersive;
    // build 阶段不直接调用平台 channel，推迟到帧末执行
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (immersive) {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        // 退出沉浸回到主界面的 edgeToEdge（与 _SystemUiUpdater 一致），
        // 先 manual 显式 show 一次：部分设备从 immersiveSticky 直接切
        // edgeToEdge 时系统栏不会自动重新显示。
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    });
  }

  /// 当前选中的 tab id（列表为空返回 null）。
  String? _currentTabId(List<TabItem> visibleTabs) {
    if (visibleTabs.isEmpty) return null;
    return visibleTabs[_selectedIndex.clamp(0, visibleTabs.length - 1)].id;
  }

  /// 封面流横屏沉浸是否生效（build 的 `immersive` 与返回链路共用同一判据）。
  bool _immersiveActive(List<TabItem> visibleTabs) =>
      _currentTabId(visibleTabs) == 'coverflow' &&
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      kCoverFlowImmersive.value;

  /// 统一「返回」链路，两个入口共用：
  /// 1. 根 [PopScope]（系统返回手势 / 物理返回键）传 `allowExitAtRoot: true`；
  /// 2. 桌面键鼠层（Esc / 鼠标侧键后退 / Alt+←）经 [DesktopInputRouter]
  ///    注册进来时传 false。
  ///
  /// 顺序：拖拽展开层 → 根栈顶页 → 当前 Tab 的壳层栈 → 退出封面流沉浸 →
  /// 回首页 → （仅系统返回）退出：TV 弹确认菜单，其余挂后台。手机在首页无内容可退
  /// 时由系统直接处理，不经过本方法（见 [_canSystemHandleBack]）。
  ///
  /// [allowExitAtRoot] 到根页面时才起作用：键盘/侧键**不允许**继续走
  /// [_onBackPressedForExit] —— 那条路经 `showToast`，而 Windows 的 Toast 是原生
  /// `MessageBoxW` 模态框（见 `windows/runner/flutter_window.cpp`），用户在输入框
  /// 或菜单里按 Esc 不该被模态框打断。返回 true = 本次返回已被消费。
  /// 预测性返回目标解析（只读）：与 [_dispatchBack] 顺序对齐，第一原则是
  /// “栈顶拦截优先、绝不穿透”。解析不出可预览路由时返回非 Pop 意图，预测手势
  /// 不接管，松手仍由框架回退普通返回。
  /// 解析某条栈顶路由的预测返回目标：
  /// 1. 页面自带双栏（[TwoPanePage]）且详情栈非空 → 先驱动详情栈顶；
  /// 2. 路由本身可预测 pop → 驱动该路由；
  /// 3. 路由因 `PopScope(canPop:false)` 拦截，但注册了页面内状态预测目标
  ///    （如设置页二/三级）→ 交给状态目标自行渲染跟手预览。
  BackIntent _intentForRouteStack(
    Route<dynamic>? top,
    NavigatorState? navigator, {
    required bool routeCanPop,
  }) {
    if (top == null || navigator == null) {
      return const StateBackIntent('empty-stack');
    }
    final coordinator = _predictiveBackCoordinator;
    final paneDetail = coordinator?.registry.paneDetailFor(top);
    if (paneDetail != null) {
      final detailTop = paneDetail.topRoute();
      final detailNav = paneDetail.navigator();
      if (detailTop != null && !detailTop.isFirst) {
        return intentForTopRoute(detailTop, detailNav);
      }
    }
    if (routeCanPop) {
      final intent = intentForTopRoute(top, navigator);
      if (intent is PopRouteIntent) return intent;
    }
    final stateTarget = coordinator?.registry.stateBackFor(top);
    if (stateTarget != null && stateTarget.canPredictStateBack) {
      return StatePredictiveBackIntent(target: stateTarget);
    }
    return routeCanPop
        ? intentForTopRoute(top, navigator)
        : const StateBackIntent('route-blocked');
  }

  BackIntent _resolveBackIntent() {
    if (!mounted) return const NoneIntent();
    // 1) 全局瞬时层：拖拽播放器展开态先收起（无背后路由，不造假预览）。
    if (playerDragActive.value) {
      return const StateBackIntent('player-drag');
    }
    // 2) 根 Navigator 栈顶：弹层 / 二级页优先于壳层；被 PopScope 拦截时停在
    //    栈顶，绝不穿透到下面的 tab/详情栈。
    final NavigatorState? rootNav = appNavigatorKey.currentState;
    final rootTop = _predictiveBackCoordinator?.registry.rootTopRoute;
    if (rootNav != null && rootTop != null && !rootTop.isFirst) {
      // 播放頁自己畫收起預覽（拉開一段、鬆手縮回迷你播放器）。
      if (rootTop is DraggablePlayerRoute) {
        return rootTop.canPredictStateBack
            ? StatePredictiveBackIntent(target: rootTop)
            : const StateBackIntent('player-page');
      }
      return _intentForRouteStack(rootTop, rootNav, routeCanPop: true);
    }
    final tabs = context.read<TabConfigProvider>().visibleTabs;
    final bool desktop = isDesktopLayout(context);
    // 3) 当前生效壳层：严格保持各壳现有 maybePop 顺序。
    if (desktop) {
      final shell = _desktopShellKey.currentState;
      if (shell != null) {
        // 桌面壳：详情面板栈 → 中央栈。
        final detailTop = shell.activeDetailTopRoute;
        final detailNav = shell.activeDetailNavigator;
        if (detailTop != null && !detailTop.isFirst) {
          return _intentForRouteStack(
            detailTop,
            detailNav,
            routeCanPop: detailNav?.canPop() ?? false,
          );
        }
        final centralTop = shell.activeCentralTopRoute;
        final centralNav = shell.activeCentralNavigator;
        if (centralTop != null) {
          final intent = _intentForRouteStack(
            centralTop,
            centralNav,
            routeCanPop: centralNav?.canPop() ?? false,
          );
          if (intent is PopRouteIntent ||
              intent is StatePredictiveBackIntent) {
            return intent;
          }
          return const StateBackIntent('central-root-state');
        }
      }
    } else {
      final shell = _responsiveShellKey.currentState;
      if (shell != null) {
        final centralNav = shell.activeTabNavigator;
        final centralTop = shell.activeTabTopRoute;
        // 响应式壳三段式：中央栈可 pop → 详情栈 → 中央栈根路由（PopScope 状态）。
        if (centralNav != null && centralNav.canPop()) {
          return _intentForRouteStack(
            centralTop,
            centralNav,
            routeCanPop: true,
          );
        }
        final detailNav = shell.activeDetailNavigator;
        final detailTop = shell.activeDetailTopRoute;
        if (detailNav != null && detailNav.canPop()) {
          return _intentForRouteStack(
            detailTop,
            detailNav,
            routeCanPop: true,
          );
        }
        if (centralTop != null) {
          final intent = _intentForRouteStack(
            centralTop,
            centralNav,
            routeCanPop: false,
          );
          if (intent is StatePredictiveBackIntent) return intent;
          return const StateBackIntent('central-root-state');
        }
      }
    }
    // 4) 壳层状态：封面流沉浸 → 非首页回首页 → 根级退出。
    if (_immersiveActive(tabs)) {
      return const StateBackIntent('coverflow-immersive');
    }
    if (_selectedIndex != 0) {
      return const StateBackIntent('tab-to-home');
    }
    return const ExitIntent(canExit: true);
  }

  /// 普通返回命令式执行器：拖拽展开收起 / 根栈 / 壳层 / 沉浸 / 回首页 / 退出。
  /// 返回 true = 本次返回已被消费。
  Future<bool> _dispatchBack({required bool allowExitAtRoot}) async {
    // 上滑拖拽展开中：返回键先收起覆盖层，回到 MiniPlayer。
    if (playerDragActive.value) {
      playerDragActive.value = false;
      playerExpansion.value = 0.0;
      return true;
    }
    // 后半段有 await，先把要读 context 的四项取成快照（避免跨异步间隙用 context）。
    final NavigatorState? rootNav = appNavigatorKey.currentState;
    final List<TabItem> visibleTabs =
        context.read<TabConfigProvider>().visibleTabs;
    final bool desktop = isDesktopLayout(context);
    final bool immersive = _immersiveActive(visibleTabs);
    // 根栈上还盖着别的页面（完整播放页、车机 dockMode 重定向到根的歌单页等）：
    // 交给它自己的返回语义。播放页的 PopScope 已排好「退 Zen → 退出编辑 →
    // 收起播放页」的优先级，这里不重复判断。
    //
    // 判据只能是 canPop：本 State 的 route 是根栈第一条，canPop=false 时说明
    // 顶栏就是它，才继续往壳层走。系统返回键到达本方法时根栈必然 canPop=false
    // （那条 route 的 PopScope 已把返回吃掉），所以两个入口不会互相重入。
    if (rootNav != null && rootNav.canPop()) {
      // ignore: discarded_futures
      await rootNav.maybePop();
      return true;
    }
    // 桌面布局：先回退当前 Tab 的中央内容栈（详情页返回），空栈才继续。
    if (desktop) {
      if (await _desktopShellKey.currentState?.maybePop() ?? false) return true;
    } else if (await _responsiveShellKey.currentState?.maybePop() ?? false) {
      return true;
    }
    if (!mounted) return false;
    if (immersive) {
      kCoverFlowImmersive.value = false;
      return true;
    }
    if (_selectedIndex != 0) {
      // 主导航页面先返回首页，只有首页继续执行返回退出。
      debugPrint('[MainNavigation] back tab=${_currentTabId(visibleTabs)} -> home');
      setState(() => _selectedIndex = 0);
      return true;
    }
    if (!allowExitAtRoot) return false;
    _onBackPressedForExit();
    return true;
  }

  /// 桌面「前进」（鼠标侧键前进 / Alt+→）：重建当前 Tab 最近一次后退掉的详情页。
  ///
  /// 前进历史挂在各壳层（`DesktopShellState` / `ResponsiveShellState`），
  /// 本方法只做分发。返回 true = 有前进历史并已 push。
  bool _dispatchForward() {
    if (isDesktopLayout(context)) {
      return _desktopShellKey.currentState?.goForward() ?? false;
    }
    return _responsiveShellKey.currentState?.goForward() ?? false;
  }

  /// [ResponsiveShell.onSecondaryRouteChanged] 上报当前 tab 是否停在二级页面
  /// （及以后）：底栏是本 Scaffold 的 `bottomNavigationBar`，在每 tab 内层 Navigator
  /// 之外，内层页面盖不住它，只能靠 [_secondaryPageOnTop] 收起；回到一级页面时自动恢复。
  void _onSecondaryRouteChanged(bool secondary) {
    if (!mounted || _secondaryPageOnTop == secondary) return;
    setState(() => _secondaryPageOnTop = secondary);
  }

  /// 玻璃宽屏同排：当前是否真的会渲染悬浮胶囊（决定 Dock 要不要让出左侧一段）。
  ///
  /// 三项与宿主的渲染条件同源（`SecondaryMiniPlayerHost._buildHost`）：
  /// 非 TV、有正在播放的歌、非车机模式。[immersive]（封面流横屏沉浸）
  /// 时宿主透传内容、不画胶囊，故一并排除。
  ///
  /// 用 `context.select` 建一个**布尔**依赖：只有「有歌 ↔ 无歌」翻转时才重建
  /// 本布局，播放进度 / 歌名变化不触发（AGENTS §10.4.4 的窄依赖口径）。
  bool _glassRowCapsulePresent(bool immersive) {
    if (kTvBuild || immersive) return false;
    final bool hasSong = context.select<PlayerProvider, bool>(
      (p) => p.currentSong != null,
    );
    final bool carMode = context.select<CarModeProvider, bool>(
      (p) => p.enabled,
    );
    return hasSong && !carMode;
  }

  Widget _buildBody(
    BuildContext context,
    List<TabItem> visibleTabs,
    bool immersive,
  ) {
    // tv: 迷你播放器已移入顶部第一层（tv_shell.dart），悬浮宿主退场；本地 API 故障只写后台诊断日志并自动重试。
    if (kTvBuild) {
      return Column(
        children: [
          // 本地 API 异常只记后台日志，由服务层自动重试。
          Expanded(
            child: ResponsiveShell(
              key: _responsiveShellKey,
              visibleTabs: visibleTabs,
              selectedIndex: _selectedIndex,
              pageBuilder: _buildPageForTab,
              onSecondaryRouteChanged: _onSecondaryRouteChanged,
            ),
          ),
        ],
      );
    }
    // 一级与二级页面统一由悬浮播放器承载。沉浸态（封面流全屏浏览）透传
    // immersive，宿主不渲染悬浮条，保持全屏无遮挡。
    return SecondaryMiniPlayerHost(
      ownsBottomBar: true,
      immersive: immersive,
      // 宿主按「标题左对齐」判据识别一级页面（不回缩），需要当前 tab id。
      tabId: _currentTabId(visibleTabs),
      // launcher 式背景：FullPlayer 展开期间内容区整体缩小（跟随拖动距离）。
      child: _ShellRevealBackdrop(
        child: ResponsiveShell(
          key: _responsiveShellKey,
          visibleTabs: visibleTabs,
          selectedIndex: _selectedIndex,
          pageBuilder: _buildPageForTab,
          onSecondaryRouteChanged: _onSecondaryRouteChanged,
        ),
      ),
    );
  }

  /// 返回退出：TV 弹出确认菜单，其余平台直接回到桌面挂后台。
  void _onBackPressedForExit() {
    if (_isExiting) return;
    if (kTvBuild) {
      unawaited(_confirmTvExit());
      return;
    }
    unawaited(_doExit());
  }

  /// TV：弹出返回确认菜单（取消 / 后台播放 / 退出 App）。
  Future<void> _confirmTvExit() async {
    final action = await showTvExitConfirmDialog(context);
    if (!mounted) return;
    switch (action) {
      case TvExitAction.cancel:
        return;
      case TvExitAction.background:
        return _doExit();
      case TvExitAction.exitApp:
        return _exitApp();
    }
  }

  /// 回到桌面挂后台（TV「后台播放」与手机返回兜底共用）：
  /// 不杀进程、不停播放器、不停本地 Rust 服务器，重新打开瞬时恢复。
  /// 优先走原生 [method 'moveToBack']（等同按 Home），
  /// 异常时兜底 [SystemNavigator.pop]（回桌面但保留后台进程与服务器）。
  Future<void> _doExit() async {
    if (_isExiting) return;
    _isExiting = true;
    try {
      await context.read<PlayerProvider>().flushPersistence();
      await _taskChannel.invokeMethod<void>('moveToBack');
    } catch (_) {
      await SystemNavigator.pop();
    } finally {
      _isExiting = false;
    }
  }

  /// TV「退出 App」：停音乐 → 停本地 Rust 服务 → 结束任务回桌面。
  ///
  /// 与 [_doExit] 的区别：这里是**真退出**，音乐输出与本地服务都会关闭，
  /// 不保留后台播放；重新打开为冷启动。每步独立 try/catch：任一步失败
  /// 都继续后续步骤，保证用户按了「退出 App」就一定能回到桌面。
  /// 平台收尾：Android/TV 走 task 通道结束任务；Windows 走托盘退出握手
  /// （[finishWindowsAppExit]）真正结束整个进程，定时关闭「结束后减少
  /// 待机耗电」与 TV 退出菜单共用本方法。
  Future<void> _exitApp() async {
    if (_isExiting || !mounted) return;
    _isExiting = true;
    final player = context.read<PlayerProvider>();
    try {
      await player.stopForAppExit();
    } catch (error, stack) {
      DiagnosticLogger.instance.e('退出 App：停止播放失败 $error\n$stack');
    }
    try {
      await KugouApiServer.stop();
    } catch (error, stack) {
      DiagnosticLogger.instance.e('退出 App：停止本地服务失败 $error\n$stack');
    }
    if (Platform.isWindows) {
      // Windows：task 通道只在 Android/TV 的 MainActivity 注册，invoke 必然
      // MissingPluginException；而兜底的 SystemNavigator.pop 在 Windows 引擎里
      // 只是重投一条 WM_CLOSE，托盘可用时原生仅隐藏窗口、进程常驻（之前定时
      // 关闭退出后「进程没退」的根因）。改走托盘退出握手 finishExit：
      // SetQuitOnClose(true) + Destroy → WM_DESTROY → 整个进程退出。
      try {
        await finishWindowsAppExit();
      } catch (error, stack) {
        DiagnosticLogger.instance.e(
          '退出 App：finishExit 失败，直接结束进程 $error\n$stack',
        );
        // 播放落盘（stopForAppExit）与本地服务停止都已完成，硬退安全；
        // 不能退回 SystemNavigator.pop（见上），否则窗口藏进托盘进程常驻。
        exit(0);
      }
    } else {
      try {
        await _taskChannel.invokeMethod<void>('exitApp');
      } catch (error, stack) {
        DiagnosticLogger.instance.e('退出 App：结束任务失败，回退桌面 $error\n$stack');
        await SystemNavigator.pop();
      }
    }
    _isExiting = false;
  }

}

/// 底部 NavigationBar 的 tab 图标（胶囊由别处画，见下）。
///
/// **当前实现**：本类只负责**图标**，胶囊与回弹都在 `responsive_layout.dart` 的
/// `_CapsuleBounce`（两处口径互指，改任一处先看另一处）。
/// - 图标：**静态切换** —— [selected] 直接决定取 filled 还是 outlined
///   （见下方 `build`），不做淡入/位移，也不在弹跳过程中切换；
/// - 胶囊：`ResponsiveScaffold` 把 `icon` 整个包进 `_CapsuleBounce`，由它画
///   secondaryContainer 实心 StadiumBorder（64×32，与 M3 原生胶囊同规格），
///   原生 `NavigationIndicator` 经 `indicatorColor: Colors.transparent` 关掉
///   —— 原生那条是沿 `easeInOutCubicEmphasized` 的单轴 X 缩放 0.4 → 1.0
///   （SDK `navigation_bar.dart` 的 `NavigationIndicator.build`，行号随版本漂移
///   故不写死）；
/// - 回弹：**只作用于胶囊背景层**的 `Transform.scaleX`（图标保持不动）——
///   80ms `Curves.easeOutCubic` 拉伸 1 → 1.2，随后由 m3e_core 官方预设
///   `M3EMotion.standardPopup`（stiffness 1000 / damping 0.6，过冲 ≈9.5%）
///   弹簧弹回 1.2 → 1.0；一次性 Ticker，收敛即停，无常驻帧；
/// - 触发：点击（`_handleDestinationSelected`）或 selected false→true
///   （`_CapsuleBounce.didUpdateWidget`）；背景图模式下胶囊隐藏。
///
/// **文字行为**：由 `NavigationBarThemeData.labelBehavior` 控制，跟随用户在
/// 设置页「底部导航栏文字」的三档选择（仅当前页 / 始终显示 / 始终不显示，
/// 默认仅当前页）；`NavigationDestination.label` 传真实标题，既用于显示也用于
/// 无障碍朗读。
///
/// 不使用 NavigationDestination.selectedIcon（Flutter 原生内部是硬切）。
class _AnimatedTabIcon extends StatelessWidget {
  /// 类名沿用历史（早期确有动画），现行实现是静态切换，未改名以免牵动全部
  /// `destinations` 构造点。
  final bool selected;
  final IconData outlinedIcon;
  final IconData filledIcon;

  const _AnimatedTabIcon({
    required this.selected,
    required this.outlinedIcon,
    required this.filledIcon,
  });

  @override
  Widget build(BuildContext context) {
    // 公开版偏好：底部导航栏图标不做浮动/胶囊动画，直接静态切换，
    // 简洁、不跳动。
    return Icon(selected ? filledIcon : outlinedIcon);
  }
}
