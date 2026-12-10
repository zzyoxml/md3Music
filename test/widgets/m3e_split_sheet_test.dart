// split button 尾段 → 弹簧锚定菜单（m3e_core 的 `SplitButtonMenuStyle.popup`）
// 的仓内封装契约。
//
// 锁四件事：
// 1. `splitMenuDecoration` 产出的 decoration 确实选了 popup 分支，且面板配色/
//    圆角/elevation 与仓内菜单语汇一致（**不能**退回库内建样式）；
// 2. 该 decoration 接进 M3ESplitButton 后，点尾段会展开菜单，选中条目经
//    `onSelected` 回传 value（页面侧唯一依赖的行为）；
// 3. 禁用态点尾段不展开；
// 4. `SplitPlayAllEntry`：主段单击只播放、不展开菜单、不误触附加动作。
//
// 第 2、3 条同时是**库升级回归闸门**：升级 m3e_core 后若 split 的菜单分支行为
// 变了（改走 bottomSheet、或禁用态仍可点），本文件会先红。
//
// 为什么用 popup 而不是 bottomSheet：库的 bottomSheet 分支直调
// `showModalBottomSheet`，外框恒为普通 Material 面板（无注入点换玻璃）、不做
// 悬浮胶囊避让，且在顶栏会盖住整屏，与「点尾段选个动作」的轻量语义不符。

import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
// 用 material_ui 的 MaterialApp：m3e_core 与 app.dart 同源，用 `flutter/material`
// 的同名类会踩「同名不同型」陷阱（AGENTS §4.13）。
import 'package:material_ui/material_ui.dart' as mu;

import 'package:md3music/widgets/m3e_split_sheet.dart';

/// 泵一颗带 splitMenuDecoration 的按钮。
///
/// **必须放在 AppBar 里**，不能用 `Center` 包：split 的 popup 会按
/// `triggerRenderBox` 算锚点，并在 post-frame 后校验锚点几何；首帧布局若被
/// `Center` 改动过一次，它会判定「布局变了」而**立即自动关闭**，于是断言
/// 永远看不到菜单项。真实调用点（G/I/J 三处）也都在 AppBar，这里才同构。
mu.Widget _host({
  bool enabled = true,
  void Function(String)? onSelected,
  void Function()? onPressed,
}) {
  return mu.MaterialApp(
    home: mu.Scaffold(
      appBar: mu.AppBar(
        title: const mu.Text('播放历史'),
        actions: [
          mu.Builder(
            builder: (context) => M3ESplitButton<String>(
              enabled: enabled,
              label: '播放全部',
              leadingIcon: mu.Icons.play_arrow,
              decoration: splitMenuDecoration(context),
              items: const [
                M3ESplitButtonItem(value: 'shuffle', child: mu.Text('随机播放')),
              ],
              onPressed: onPressed ?? () {},
              onSelected: onSelected,
            ),
          ),
        ],
      ),
      body: const mu.SizedBox.shrink(),
    ),
  );
}

/// 空回调：只为构造 [SplitEntryAction]（该构造函数要求非空 onTap）。
void _noop() {}

/// 点尾段。
///
/// 不能直接点箭头图标：尾段的 InkWell 覆盖「左内衬 + 图标 + 右内衬」整块
/// （sm 档约 46dp），图标只是其中居中的小元素；按按钮右缘往里量才稳定。
Future<void> _tapTrailing(WidgetTester tester) async {
  final box = tester.getRect(find.byType(M3ESplitButton<String>));
  await tester.tapAt(mu.Offset(box.right - 16, box.center.dy));
  await tester.pumpAndSettle();
}

void main() {
  group('splitMenuDecoration', () {
    testWidgets('选中 popup 分支，面板取 token 色而非库内建默认', (tester) async {
      late M3ESplitButtonDecoration decoration;
      late mu.ColorScheme scheme;
      await tester.pumpWidget(
        mu.MaterialApp(
          home: mu.Scaffold(
            body: mu.Builder(
              builder: (context) {
                decoration = splitMenuDecoration(context);
                scheme = mu.Theme.of(context).colorScheme;
                return const mu.SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      expect(decoration.menuStyle, SplitButtonMenuStyle.popup);

      // 面板必须是本仓指定的 token 色，否则会退回库内建表面色、
      // 在壁纸/深色模式下与全站菜单不同档。
      expect(decoration.menuBackgroundColor, scheme.surfaceContainerHigh);
      expect(decoration.menuForegroundColor, scheme.onSurface);

      final popup = decoration.popupDecoration;
      expect(popup, isNotNull);
      expect(popup!.backgroundColor, scheme.surfaceContainerHigh);

      // 圆角与 elevation 是仓内菜单语汇（不是库默认值）。
      expect(popup.borderRadius, mu.BorderRadius.circular(12));
      expect(popup.elevation, 3);
    });

    testWidgets('动作项自带图标与文案（不让库把 IconData 画成乱码）', (tester) async {
      late mu.Color surfaceColor;
      await tester.pumpWidget(
        mu.MaterialApp(
          home: mu.Scaffold(
            body: mu.Builder(
              builder: (context) {
                surfaceColor = mu.Theme.of(context).colorScheme.onSurface;
                return mu.Column(
                  children: [
                    splitMenuAction(
                      context: context,
                      icon: mu.Icons.shuffle,
                      label: '随机播放',
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );

      final icon = tester.widget<mu.Icon>(find.byType(mu.Icon));
      expect(icon.icon, mu.Icons.shuffle);
      expect(icon.color, surfaceColor);
      // 文案由 Row 显式提供，不能落进库的 IconData.toString() 分支。
      expect(find.text('随机播放'), findsOneWidget);
    });
  });

  group('尾段点击', () {
    testWidgets('展开菜单并把选中值回传 onSelected', (tester) async {
      String? picked;
      await tester.pumpWidget(_host(onSelected: (v) => picked = v));
      await tester.pumpAndSettle();

      await _tapTrailing(tester);

      // 菜单已展开：条目文案可见。
      expect(find.text('随机播放'), findsOneWidget);

      await tester.tap(find.text('随机播放'));
      await tester.pumpAndSettle();

      expect(picked, 'shuffle');
    });

    testWidgets('禁用态点尾段不展开菜单', (tester) async {
      await tester.pumpWidget(_host(enabled: false));
      await tester.pumpAndSettle();

      await _tapTrailing(tester);

      expect(find.text('随机播放'), findsNothing);
    });
  });

  group('SplitPlayAllEntry', () {
    mu.Widget entryHost({required List<SplitEntryAction> actions}) {
      return mu.MaterialApp(
        home: mu.Scaffold(
          appBar: mu.AppBar(
            title: const mu.Text('榜单'),
            actions: [
              SplitPlayAllEntry(onPlayAll: () {}, actions: actions),
            ],
          ),
          body: const mu.SizedBox.shrink(),
        ),
      );
    }

    testWidgets('无附加动作时退化成单颗播放钮，不出分体尾巴', (tester) async {
      await tester.pumpWidget(entryHost(actions: const []));
      await tester.pumpAndSettle();

      expect(find.byType(M3ESplitButton<String>), findsNothing);
      expect(find.byIcon(mu.Icons.play_arrow), findsOneWidget);
    });

    testWidgets('有附加动作时：主段只留图标、不渲染文案', (tester) async {
      await tester.pumpWidget(entryHost(actions: const [
        SplitEntryAction(
          value: 'shuffle',
          icon: mu.Icons.shuffle,
          label: '随机播放',
          onTap: _noop,
        ),
      ]));
      await tester.pumpAndSettle();

      // 主段「播放全部」的文字必须不存在（顶栏里会被撑宽、与旁边圆钮不成比例），
      // 但图标要在。文案仍经 leadingTooltip 保留，供悬停与读屏使用。
      expect(find.text('播放全部'), findsNothing);
      expect(find.byIcon(mu.Icons.play_arrow), findsOneWidget);
    });

    testWidgets('有附加动作时：主段单击只播放、尾段才展开菜单', (tester) async {
      var played = 0;
      var shuffled = 0;
      await tester.pumpWidget(
        mu.MaterialApp(
          home: mu.Scaffold(
            appBar: mu.AppBar(
              title: const mu.Text('榜单'),
              actions: [
                SplitPlayAllEntry(
                  onPlayAll: () => played++,
                  actions: [
                    SplitEntryAction(
                      value: 'shuffle',
                      icon: mu.Icons.shuffle,
                      label: '随机播放',
                      onTap: () => shuffled++,
                    ),
                  ],
                ),
              ],
            ),
            body: const mu.SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(M3ESplitButton<String>), findsOneWidget);

      // 主段：点按钮左半 = 直接播放，不展开菜单。
      final box = tester.getRect(find.byType(M3ESplitButton<String>));
      await tester.tapAt(mu.Offset(box.left + 20, box.center.dy));
      await tester.pumpAndSettle();
      expect(played, 1);
      expect(find.text('随机播放'), findsNothing);

      // 尾段：点右缘 = 展开菜单，选中后才执行附加动作。
      await tester.tapAt(mu.Offset(box.right - 16, box.center.dy));
      await tester.pumpAndSettle();
      expect(find.text('随机播放'), findsOneWidget);

      await tester.tap(find.text('随机播放'));
      await tester.pumpAndSettle();
      expect(shuffled, 1);
      // 附加动作不该顺带触发主段的播放全部。
      expect(played, 1);
    });
  });
}
