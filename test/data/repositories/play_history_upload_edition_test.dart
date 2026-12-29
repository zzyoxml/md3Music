// 「播放历史上传通道」设置项的默认值与取值收敛。
//
// 钉住：① 从未设置过默认概念版；② 只有显式 'standard' 才走旧版，
// 其余非法值一律回落概念版；③ setter 也做同样收敛。
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('从未设置过：默认酷狗概念版', () async {
    expect(
      await SettingsRepository().getPlayHistoryUploadEdition(),
      SettingsRepository.playHistoryUploadEditionConcept,
    );
  });

  test('显式 standard 持久化并可读回', () async {
    final repo = SettingsRepository();
    await repo.setPlayHistoryUploadEdition(
      SettingsRepository.playHistoryUploadEditionStandard,
    );
    expect(
      await repo.getPlayHistoryUploadEdition(),
      SettingsRepository.playHistoryUploadEditionStandard,
    );
  });

  test('非法存储值回落概念版', () async {
    SharedPreferences.setMockInitialValues({
      'settings_play_history_upload_edition': 'unknown',
    });
    expect(
      await SettingsRepository().getPlayHistoryUploadEdition(),
      SettingsRepository.playHistoryUploadEditionConcept,
    );
  });

  test('setter 收到非法值也写成概念版', () async {
    final repo = SettingsRepository();
    await repo.setPlayHistoryUploadEdition('bogus');
    expect(
      await repo.getPlayHistoryUploadEdition(),
      SettingsRepository.playHistoryUploadEditionConcept,
    );
  });

  test('读取数据源默认概念版，且与上传通道相互独立', () async {
    final repo = SettingsRepository();
    expect(
      await repo.getPlayHistoryReadSource(),
      SettingsRepository.playHistoryReadSourceConcept,
    );
    await repo.setPlayHistoryReadSource(
      SettingsRepository.playHistoryReadSourceStandard,
    );
    expect(
      await repo.getPlayHistoryReadSource(),
      SettingsRepository.playHistoryReadSourceStandard,
    );
    // 读取源改了，上传通道仍是默认概念版
    expect(
      await repo.getPlayHistoryUploadEdition(),
      SettingsRepository.playHistoryUploadEditionConcept,
    );
    // 改上传通道不影响读取源
    await repo.setPlayHistoryUploadEdition(
      SettingsRepository.playHistoryUploadEditionStandard,
    );
    expect(
      await repo.getPlayHistoryReadSource(),
      SettingsRepository.playHistoryReadSourceStandard,
    );
  });

  test('读取数据源非法值回落概念版', () async {
    SharedPreferences.setMockInitialValues({
      'settings_play_history_read_source': 'bogus',
    });
    expect(
      await SettingsRepository().getPlayHistoryReadSource(),
      SettingsRepository.playHistoryReadSourceConcept,
    );
  });
}