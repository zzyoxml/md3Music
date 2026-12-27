import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Brightness, ColorScheme;
import 'package:kupod_musicdisk/core/utils/artwork_color_extractor.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/data/repositories/song_match_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _albumArt = 'content://media/external/audio/albumart/42';

Song _song({String? artworkUri, String? localPath, bool isOnline = false}) =>
    Song(
      id: 'local_$localPath',
      title: 't',
      artist: 'a',
      album: 'b',
      duration: const Duration(minutes: 3),
      localPath: localPath,
      artworkUri: artworkUri,
      isOnline: isOnline,
    );

/// 只含一张内嵌封面的最小 ID3v2.3 文件。
Uint8List _mp3With(Uint8List png) {
  final body = <int>[
    0, ...ascii.encode('image/png'), 0, 3, 0, ...png,
  ];
  final n = body.length;
  final frame = <int>[
    ...ascii.encode('APIC'),
    n >> 24 & 255, n >> 16 & 255, n >> 8 & 255, n & 255, 0, 0,
    ...body,
  ];
  final t = frame.length;
  return Uint8List.fromList([
    ...ascii.encode('ID3'), 3, 0, 0,
    t >> 21 & 127, t >> 14 & 127, t >> 7 & 127, t & 127,
    ...frame,
    for (var i = 0; i < 20; i++) ...[
      0xFF, 0xFB, 0x90, 0x00,
      ...List<int>.filled(413, 0),
    ],
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SongMatchRepository.debugResetForTest();
  });

  test('MediaStore 专辑图地址改从歌曲文件取色', () {
    expect(
      colorArtworkUriFor(
        _song(artworkUri: _albumArt, localPath: '/storage/Music/a.mp3'),
      ),
      'local:///storage/Music/a.mp3',
    );
  });

  test('网络封面与磁盘封面文件原样使用', () {
    for (final uri in ['https://img.invalid/a.jpg', 'file:///x/cover.jpg']) {
      expect(
        colorArtworkUriFor(_song(artworkUri: uri, localPath: '/x/a.mp3')),
        uri,
      );
    }
    expect(colorArtworkUriFor(null), isNull);
    expect(colorArtworkUriFor(_song(isOnline: true)), isNull);
  });

  test('单曲使用在线封面时，取色也用在线封面', () async {
    const path = '/storage/Music/a.mp3';
    await SongMatchRepository().ensureLoaded();
    await SongMatchRepository().put(
      SongMatchInfo.fromJson('local_$path', {
        'hash': 'h',
        'artworkUri': 'https://img.invalid/m.jpg',
        'preferOnlineCover': true,
      }),
    );
    expect(
      colorArtworkUriFor(_song(artworkUri: _albumArt, localPath: path)),
      'https://img.invalid/m.jpg',
    );
  });

  /// 生成左右各半的封面，写成本地歌曲后取色。
  Future<ui.Color?> extractFrom(ui.Color left, ui.Color right) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawRect(
        const ui.Rect.fromLTWH(0, 0, 40, 64),
        ui.Paint()..color = left,
      )
      ..drawRect(
        const ui.Rect.fromLTWH(40, 0, 24, 64),
        ui.Paint()..color = right,
      );
    final image = await recorder.endRecording().toImage(64, 64);
    final png = (await image.toByteData(
      format: ui.ImageByteFormat.png,
    ))!.buffer.asUint8List();
    final dir = await Directory.systemTemp.createTemp('kupod_color_');
    try {
      final file = File('${dir.path}/歌 曲.mp3');
      await file.writeAsBytes(_mp3With(png));
      // 播放解析后 localPath 会变成 file:// 形态
      return await ArtworkColorExtractor.extract(
        colorArtworkUriFor(
          _song(artworkUri: _albumArt, localPath: file.uri.toString()),
        ),
      );
    } finally {
      await dir.delete(recursive: true);
    }
  }

  const gray = ui.Color(0xFF404040);
  const orange = ui.Color(0xFFA76F36);
  const blue = ui.Color(0xFF2050C0);

  testWidgets('本地歌曲能从内嵌封面取到颜色', (tester) async {
    await tester.runAsync(() async {
      final color = (await extractFrom(blue, blue))!;
      expect(color.b, greaterThan(color.r));
      expect(color.b, greaterThan(color.g));
    });
  });

  testWidgets('封面唯一的彩色是橘棕色时取橘棕色', (tester) async {
    await tester.runAsync(() async {
      final color = (await extractFrom(gray, orange))!;
      expect(color.r, greaterThan(color.g));
      expect(color.g, greaterThan(color.b));
    });
  });

  testWidgets('取到封面原色，不调整亮度与饱和度', (tester) async {
    await tester.runAsync(() async {
      final color = (await extractFrom(orange, orange))!;
      expect((color.r - orange.r).abs(), lessThan(0.02));
      expect((color.g - orange.g).abs(), lessThan(0.02));
      expect((color.b - orange.b).abs(), lessThan(0.02));
    });
  });

  testWidgets('深色背景上的封面色与深色主题的主色一致', (tester) async {
    await tester.runAsync(() async {
      const url = 'file:///unused';
      expect(await ArtworkColorExtractor.extractOnDark(url), isNull);
      final dir = await Directory.systemTemp.createTemp('kupod_color_');
      try {
        final file = File('${dir.path}/a.mp3');
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawColor(
          const ui.Color(0xFF141B22),
          ui.BlendMode.src,
        );
        final image = await recorder.endRecording().toImage(64, 64);
        final png = (await image.toByteData(
          format: ui.ImageByteFormat.png,
        ))!.buffer.asUint8List();
        await file.writeAsBytes(_mp3With(png));
        final uri = 'local://${file.path}';
        final seed = (await ArtworkColorExtractor.extract(uri))!;
        final onDark = (await ArtworkColorExtractor.extractOnDark(uri))!;
        final primary = ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ).primary;
        expect((onDark.r - primary.r).abs(), lessThan(0.02));
        expect((onDark.g - primary.g).abs(), lessThan(0.02));
        expect((onDark.b - primary.b).abs(), lessThan(0.02));
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  testWidgets('黑白封面取不到颜色', (tester) async {
    await tester.runAsync(() async {
      expect(await extractFrom(gray, const ui.Color(0xFF808080)), isNull);
    });
  });
}
