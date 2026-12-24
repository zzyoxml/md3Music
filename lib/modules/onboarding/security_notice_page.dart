import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/build_flags.dart';
import '../../core/layout/page_layout.dart';
import '../../core/theme/app_dimens.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../player/car_mode_panel.dart';

/// 安全提示页（首启流程第一屏，位于用户协议之前）。
///
/// 只讲两件与「用起来会不会出事」直接相关的事，不掺协议条款：
/// 1. **账号与登录安全** —— 登录走酷狗官方接口，密码在本地加盐加密后才上行，
///    账号密码不落盘，本地只留登录凭证；
/// 2. **下载渠道安全** —— 只在 GitHub 开源仓库 / 官网装，第三方包的恶意程序与
///    「付费版」骗局都要提前挑明。
///
/// 之所以单独成页而不是塞进用户协议正文：用户协议是一屏密集条款，首启时几乎
/// 没人逐条读；而这两条属于「读到就能避坑」的操作指引，必须让人真看见。
class SecurityNoticePage extends StatefulWidget {
  /// 看完后回调（首次启动时跳到用户协议页，已同意过则不再展示）。
  final VoidCallback onAgreed;

  /// 是否为首次启动（决定能否系统返回跳过）。
  final bool isFirstLaunch;

  /// 仅查看模式（设置 → 关于 中进入）：
  /// - 允许系统返回/物理返回关闭
  /// - 隐藏勾选与「下一步」按钮
  /// - 不写入已同意标记
  final bool isReview;

  const SecurityNoticePage({
    super.key,
    required this.onAgreed,
    this.isFirstLaunch = true,
    this.isReview = false,
  });

  @override
  State<SecurityNoticePage> createState() => _SecurityNoticePageState();
}

class _SecurityNoticePageState extends State<SecurityNoticePage>
    with CarModePanelSuppressor<SecurityNoticePage> {
  // 默认勾选：本页只在首启/复看时出现，默认勾上省去一次手动点击
  // （与用户协议页同一取向）。
  bool _agreed = true;

  /// SharedPreferences key：标记用户已看过安全提示。
  /// 与用户协议各用各的 key：以后追加条款时不至于让老用户重走整条首启流程。
  static const String _kAcceptedKey = 'security_notice_accepted_v1';

  @override
  void initState() {
    super.initState();
    // 本页不显示车机模式常驻播放器面板
    suppressCarModePanel();
  }

  @override
  void dispose() {
    releaseCarModePanel();
    super.dispose();
  }

  Future<void> _onNext() async {
    // 按下确认即视为已读：TV 遥控器在勾选框上按 OK 会取消勾选，
    // 若因此禁用按钮，焦点就再也落不到「下一步」（禁用按钮不可聚焦）。
    if (!_agreed) setState(() => _agreed = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kAcceptedKey, true);
    } catch (_) {}
    if (!mounted) return;
    widget.onAgreed();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 仅查看模式有顶栏：毛玻璃形态（与液态玻璃互斥，共用底栏开关）下换透明
    // 栏体 + 模糊背景层，内容整体让出顶栏高度。
    final bool frost = widget.isReview &&
        !glassAppBarFloats() &&
        frostAppBarFloats(context);
    final double topInset = frost ? glassTopContentInset(context) : 0;
    return PopScope(
      // review 模式 / 非首次启动：允许返回；首次启动禁止返回跳过。
      canPop: widget.isReview || !widget.isFirstLaunch,
      child: Scaffold(
        extendBodyBehindAppBar: frost,
        appBar: widget.isReview
            ? (frost
                ? glassAppBar(context, title: const Text('安全提示'))
                : AppBar(title: const Text('安全提示')))
            : null,
        body: ContentWidth(
          maxWidth: AppLayout.readableMaxWidth,
          child: SafeArea(
            top: !frost,
            child: Padding(
            padding: EdgeInsets.only(top: topInset),
            child: Column(
              children: [
                if (!widget.isReview) ...[
                  const SizedBox(height: AppSpacing.xl),
                  Icon(
                    Icons.gpp_good_outlined,
                    size: 56,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    '安全提示',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xl,
                    ),
                    child: Text(
                      '开始使用前，请花十秒确认下面两件事。',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ] else
                  const SizedBox(height: AppSpacing.sm),
                // 两张提示卡（可滚动）
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xl,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _NoticeCard(
                          icon: Icons.lock_outline,
                          title: '账号与登录安全',
                          lines: const [
                            '应用登录遵循 KUGOU 官方登录接口规范，密码将在本地加盐、加密后传输至官方。',
                            '盐与公钥均由官方相同方法加密获取。',
                            '账号密码仅用于该登录接口，不予保存本地仅存储登录凭证',
                            'app 不会在线存储账号密码和任何用户个人信息，也不会上传到任何服务器存储。'
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        _NoticeCard(
                          icon: Icons.verified_outlined,
                          title: '下载渠道安全',
                          lines: const [
                            '请务必在 GitHub zzyoxml/MD3Music 开源仓库或者官网等可信渠道下载安装。',
                            '请勿下载非可信渠道版本，切勿到第三方下载，避免下载到恶意程序。',
                          ],
                          // 骗子话术单独强调：这是本页唯一需要"看错就吃亏"的一条。
                          footnote: '如果你是付费下载的，那你被骗了，不要支付任何费用！',
                        ),
                        const SizedBox(height: AppSpacing.xl),
                      ],
                    ),
                  ),
                ),
                // 底部勾选 + 下一步（review 模式不展示）
                if (!widget.isReview) _buildFooter(context),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 壁纸开启时透明，与正文区透明度一致（与用户协议页同款）。
    final useBackgroundImage =
        context.watch<ThemeProvider>().useBackgroundImage;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: useBackgroundImage
            ? colorScheme.surface.withValues(alpha: 0.2)
            : colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outlineVariant, width: 0.5),
        ),
      ),
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(() => _agreed = !_agreed),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: _agreed,
                      onChanged: (v) => setState(() => _agreed = v ?? false),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '我已阅读并了解以上安全提示',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              // TV：主动作拿首焦点，避免首停点落在勾选框上
              autofocus: kTvBuild,
              // 始终可点：按下即自动勾选并继续
              onPressed: _onNext,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: const Text('下一步'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条提示卡：图标 + 标题 + 若干行说明，可带一行强调脚注。
///
/// 卡片整体不可点（无 `onTap`），因此只按普通容器渲染语义：内部每行文本各自
/// 成节点，读屏按阅读顺序念完，不会与内层动作抢停点。
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({
    required this.icon,
    required this.title,
    required this.lines,
    this.footnote,
  });

  final IconData icon;
  final String title;
  final List<String> lines;

  /// 强调脚注：底色用 errorContainer，图标与文字用 onErrorContainer。
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colorScheme.outlineVariant, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: colorScheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Text(
                title,
                style: textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 无文本的装饰性圆点：读屏跳过，避免每个段落前多念一次干扰音。
                  ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 7, right: AppSpacing.sm),
                      child: Container(
                        width: 4,
                        height: 4,
                        decoration: BoxDecoration(
                          color: colorScheme.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      line,
                      style: textTheme.bodyMedium?.copyWith(height: 1.6),
                    ),
                  ),
                ],
              ),
            ),
          if (footnote != null)
            Container(
              margin: const EdgeInsets.only(top: AppSpacing.xs),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      footnote!,
                      style: textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 读取「安全提示」是否已确认。
Future<bool> isSecurityNoticeAccepted() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_SecurityNoticePageState._kAcceptedKey) ?? false;
  } catch (_) {
    return false;
  }
}
