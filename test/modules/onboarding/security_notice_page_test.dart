// 安全提示页（首启第一屏）回归。
//
// 关注三点：
// 1. 正文里两条用户明确要求的安全提示确实渲染出来（防止将来改写文案时漏条）；
// 2. 「下一步」在取消勾选后仍可点（与用户协议页同一条 TV 教训：
//    禁用按钮 canRequestFocus=false，遥控器就再也落不到按钮上）；
// 3. 点「下一步」写入独立的已读标记，且不误写用户协议那枚 key
//    —— 两枚 key 各自独立，才不会互相吞掉对方的首启流程。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/onboarding/security_notice_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> pumpPage(
    WidgetTester tester, {
    required VoidCallback onAgreed,
    bool isFirstLaunch = true,
    bool isReview = false,
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<CarModeProvider>(
            create: (_) => CarModeProvider(),
          ),
        ],
        child: MaterialApp(
          home: SecurityNoticePage(
            onAgreed: onAgreed,
            isFirstLaunch: isFirstLaunch,
            isReview: isReview,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('两条安全提示要点齐全（账号加密 / 下载渠道）', (tester) async {
    await pumpPage(tester, onAgreed: () {});

    // 账号与登录：官方接口规范 + 本地加盐加密 + 不保存密码 + 只存凭证
    expect(find.textContaining('KUGOU 官方登录接口规范'), findsOneWidget);
    expect(find.textContaining('本地加盐、加密后传输至官方'), findsOneWidget);
    expect(find.textContaining('盐与公钥均由官方相同方法加密'), findsOneWidget);
    expect(find.textContaining('账号密码仅用于该登录接口，不予保存'), findsOneWidget);
    expect(find.textContaining('本地仅存储登录凭证'), findsOneWidget);

    // 下载渠道：GitHub 仓库 / 官网 + 第三方恶意程序 + 付费骗局
    expect(find.textContaining('zzyoxml/MD3Music'), findsOneWidget);
    expect(find.textContaining('请勿下载非可信渠道版本'), findsOneWidget);
    expect(find.textContaining('避免下载到恶意程序'), findsOneWidget);
    expect(find.textContaining('如果你是付费下载的，那你被骗了'), findsOneWidget);
  });

  testWidgets('取消勾选后「下一步」仍可点，按下即自动补勾并继续', (tester) async {
    var agreedCalls = 0;
    await pumpPage(tester, onAgreed: () => agreedCalls++);

    expect(
      tester.widget<Checkbox>(find.byType(Checkbox)).value,
      isTrue,
      reason: '安全提示页默认勾选',
    );

    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);

    // 核心：未勾选时按钮不得禁用（禁用按钮在 TV 上不可聚焦）
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
      reason: '禁用按钮 canRequestFocus=false，遥控器无法选中「下一步」',
    );

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(agreedCalls, 1);
    expect(
      tester.widget<Checkbox>(find.byType(Checkbox)).value,
      isTrue,
      reason: '按下确认应自动补勾',
    );
  });

  testWidgets('写入独立已读标记，且不触碰用户协议的 key', (tester) async {
    var agreedCalls = 0;
    await pumpPage(tester, onAgreed: () => agreedCalls++);

    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();

    expect(agreedCalls, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('security_notice_accepted_v1'), isTrue);
    // 关键：不能顺手把协议也标成已同意，否则用户永远看不到协议正文
    expect(prefs.getBool('user_agreement_accepted_v1'), isNull);
    expect(await isSecurityNoticeAccepted(), isTrue);
  });

  testWidgets('复看模式（设置页进入）不显示勾选与按钮，也不写标记', (tester) async {
    var agreedCalls = 0;
    await pumpPage(
      tester,
      onAgreed: () => agreedCalls++,
      isFirstLaunch: false,
      isReview: true,
    );

    expect(find.text('安全提示'), findsWidgets);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(agreedCalls, 0);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('security_notice_accepted_v1'), isNull);
  });
}
