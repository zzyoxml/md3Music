import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/build_flags.dart';
import 'package:md3music/modules/player/full_player.dart';
import 'package:md3music/modules/player/full_player_am.dart';
import 'package:md3music/modules/player/full_player_route.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('播放页路由跟随已加载并即时更新的播放器样式', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'use_am_style_player': true});
    final theme = ThemeProvider();
    await theme.amStylePlayerReady;
    expect(theme.useAmStylePlayer, isTrue);

    late BuildContext context;
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeProvider>.value(
        value: theme,
        child: MaterialApp(
          home: Builder(
            builder: (value) {
              context = value;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    final route = fullPlayerRoute(context);
    final consumer = route.builder(context) as Consumer<ThemeProvider>;
    expect(consumer.builder(context, theme, null), isA<AmStyleFullPlayer>());

    await theme.setUseAmStylePlayer(false);
    expect(consumer.builder(context, theme, null), isA<FullPlayer>());

    await theme.setUseAmStylePlayer(true);
    expect(consumer.builder(context, theme, null), isA<AmStyleFullPlayer>());
  });

  test('AM 播放页开关默认值随构建旗标：TV 默认关闭，其它端默认开启', () async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeProvider();
    await theme.amStylePlayerReady;
    expect(theme.useAmStylePlayer, !kTvBuild);

    // 已保存的用户选择优先于平台默认值（写入与默认值相反的值验证）。
    SharedPreferences.setMockInitialValues({'use_am_style_player': kTvBuild});
    final savedTheme = ThemeProvider();
    await savedTheme.amStylePlayerReady;
    expect(savedTheme.useAmStylePlayer, kTvBuild);
  });
}
