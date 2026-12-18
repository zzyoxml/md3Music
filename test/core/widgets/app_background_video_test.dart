import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/widgets/app_background.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

/// 壁纸层按素材类型分流的回归：`.mp4` 走视频层，其余走图片层。
///
/// ⚠️ 本用例刻意全部使用**不存在**的 `.mp4` 路径：widget 测试环境没有
/// video_player 的宿主实现，真去 `initialize()` 会永久挂住（实测 10 分钟不返回）。
/// 组件接线与「是否走视频分支」不需要真解码就能验证；真实解码由真机/桌面端承载。
void main() {
  Future<void> pumpBackground(
    WidgetTester tester, {
    required String? path,
  }) async {
    SharedPreferences.setMockInitialValues({
      'flutter.use_background_image': true,
    });
    final tp = ThemeProvider(initialUseBackgroundImage: true);
    // 构造期会异步读一次 prefs 并覆盖字段；先等它落定再设置路径，
    // 否则本用例的路径会被那次加载清成 null（详见 default_wallpaper_fallback_test）。
    // ⚠️ 必须包在 runAsync 里：testWidgets 用 FakeAsync，直接 await 真实
    // Future.delayed 会永久挂起（时间不会自己前进）。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tp.setBackgroundImagePath(path);
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeProvider>.value(
        value: tp,
        child: const MaterialApp(
          home: Scaffold(body: Stack(children: [AppBackground()])),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('mp4 路径走视频壁纸层（而不是图片层）', (tester) async {
    await pumpBackground(tester, path: '/tmp/md3-not-exist/bg_test.mp4');

    expect(
      find.byType(WallpaperVideoHolder),
      findsWidgets,
      reason: '.mp4 必须走视频层，否则视频壁纸根本不播',
    );
    // 文件不存在 ⇒ 视频层内部回落内置默认壁纸（一个 Image 是**预期**行为，
    // 不是漏判）：这条路保证「选了视频但文件被删」不会留黑屏。
    expect(
      find.byType(VideoPlayer),
      findsNothing,
      reason: '没有可用控制器时不得渲染 VideoPlayer',
    );
  });

  testWidgets('图片路径不渲染视频层', (tester) async {
    final file = File('tmp/wallpaper_holder_test.jpg');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0]);
    addTearDown(() {
      if (file.existsSync()) file.deleteSync();
    });

    await pumpBackground(tester, path: file.path);

    expect(find.byType(WallpaperVideoHolder), findsNothing);
    expect(find.byType(Image), findsWidgets);
  });

  testWidgets('未选图时回落默认壁纸，不起视频层', (tester) async {
    await pumpBackground(tester, path: null);

    expect(find.byType(WallpaperVideoHolder), findsNothing);
    expect(find.byType(Image), findsWidgets);
  });

  testWidgets('其它视频容器（mkv）仍按图片兜底', (tester) async {
    await pumpBackground(tester, path: '/tmp/md3-not-exist/bg_test.mkv');

    expect(
      find.byType(WallpaperVideoHolder),
      findsNothing,
      reason: '本次只支持本地 mp4，其它容器不得起视频解码器',
    );
    expect(find.byType(Image), findsWidgets);
  });
}
