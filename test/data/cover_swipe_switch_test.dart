// 「播放页封面滑动切歌」开关的默认值与镜像口径。
//
// 钉住三条：① 从没落过盘时默认开启（否则存量用户的手势会静默消失）；
// ② 显式关闭后照旧（一键回退位仍在）；③ setter 必须同步内存镜像 —— 两个播放页
// 直读镜像而非读盘，镜像落后就会「设置页显示已关、播放页照旧能滑」。
//
// 注意：本文件**不要**放进 player_switch_defaults_test.dart —— 那个文件有
// 「文件内禁止给任何 notifier 赋值」的执行顺序约束（初值断言依赖进程启动状态）。
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 每个用例都把镜像复位到默认值，避免用例间串味。
    SettingsRepository.coverSwipeSwitchEnabled.value = true;
  });

  test('从没设置过：默认开启', () async {
    expect(
      await SettingsRepository().getCoverSwipeSwitchEnabled(),
      isTrue,
      reason: '未落过盘的用户必须保留现有手势，不能静默失效',
    );
  });

  test('用户显式关闭后保持关闭（一键回退位仍在）', () async {
    final repo = SettingsRepository();
    await repo.setCoverSwipeSwitchEnabled(false);
    expect(await repo.getCoverSwipeSwitchEnabled(), isFalse);
  });

  test('setter 同步内存镜像：播放页订阅它才能即时生效', () async {
    final repo = SettingsRepository();
    await repo.setCoverSwipeSwitchEnabled(false);
    expect(SettingsRepository.coverSwipeSwitchEnabled.value, isFalse);

    await repo.setCoverSwipeSwitchEnabled(true);
    expect(SettingsRepository.coverSwipeSwitchEnabled.value, isTrue);
  });

  test('getter 读盘回填镜像（重启后冷启动路径）', () async {
    SharedPreferences.setMockInitialValues({
      'settings_cover_swipe_switch': false,
    });
    SettingsRepository.coverSwipeSwitchEnabled.value = true;

    expect(await SettingsRepository().getCoverSwipeSwitchEnabled(), isFalse);
    expect(SettingsRepository.coverSwipeSwitchEnabled.value, isFalse);
  });
}
