import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/equalizer_service.dart';
import 'package:kupod_musicdisk/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('禁用系统音效默认关闭并可持久化', () async {
    final repository = SettingsRepository();

    expect(await repository.getDisableSystemAudioEffects(), isFalse);

    await repository.setDisableSystemAudioEffects(true);
    expect(await repository.getDisableSystemAudioEffects(), isTrue);

    await repository.setDisableSystemAudioEffects(false);
    expect(await repository.getDisableSystemAudioEffects(), isFalse);
  });

  test('禁用期间不绑定 Android 原生均衡器会话', () async {
    final equalizer = EqualizerService.instance;

    await equalizer.setSystemEffectsDisabled(true);
    expect(equalizer.systemEffectsDisabled, isTrue);
    expect(await equalizer.tryBind(), isFalse);

    await equalizer.setSystemEffectsDisabled(false);
    expect(equalizer.systemEffectsDisabled, isFalse);
  });

  test('關閉期間調好的頻段，打開均衡器時要先送到系統', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.kupod.musicdisk/equalizer'),
          (call) async {
            calls.add('${call.method} ${call.arguments}');
            return call.method == 'init'
                ? {'bandCount': 2, 'minLevel': -1500, 'maxLevel': 1500}
                : null;
          },
        );
    final equalizer = EqualizerService.instance;
    expect(await equalizer.tryBind(), isTrue);
    await equalizer.setBandLevel(1, 600);
    calls.clear();
    await equalizer.setEnabled(true);
    expect(calls, [
      'setBandLevel {band: 0, level: 0}',
      'setBandLevel {band: 1, level: 600}',
      'setEnabled {enabled: true}',
    ]);
  }, skip: !Platform.isWindows);
}
