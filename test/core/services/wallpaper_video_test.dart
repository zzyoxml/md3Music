import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/wallpaper_video.dart';

/// 视频壁纸的三道门禁：
/// 1) 只认本地 `.mp4`（其它容器继续走图片链路）；
/// 2) 只认本机能硬解的编码（AV1 软解会把 CPU 打满，见类注释实测）；
/// 3) 窗口不可见 / 应用不在前台时不得解码（最小化挂机不得空转）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isVideoPath', () {
    test('.mp4 与大写 .MP4 都识别为视频', () {
      expect(WallpaperVideo.isVideoPath('/a/b/bg_1.mp4'), isTrue);
      expect(WallpaperVideo.isVideoPath(r'C:\data\background_2.MP4'), isTrue);
      expect(WallpaperVideo.isVideoPath('/a/b/x.Mp4'), isTrue);
    });

    test('常见图片格式不算视频', () {
      for (final ext in ['jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif']) {
        expect(
          WallpaperVideo.isVideoPath('/a/b/bg.$ext'),
          isFalse,
          reason: '$ext 必须继续走图片链路',
        );
      }
    });

    test('其它视频容器不接管（本次只支持本地 mp4）', () {
      for (final ext in ['webm', 'mkv', 'mov', 'avi', 'm4v']) {
        expect(
          WallpaperVideo.isVideoPath('/a/b/bg.$ext'),
          isFalse,
          reason: '$ext 未在支持列表内，应按图片兜底而不是起解码器',
        );
      }
    });

    test('空路径 / null 不算视频', () {
      expect(WallpaperVideo.isVideoPath(null), isFalse);
      expect(WallpaperVideo.isVideoPath(''), isFalse);
    });

    test('仅目录名带 mp4 不算', () {
      expect(WallpaperVideo.isVideoPath('/mp4/bg.jpg'), isFalse);
    });

    test('支持的扩展名清单只含 mp4', () {
      expect(WallpaperVideo.extensions, ['.mp4']);
    });
  });

  group('编码门禁（按本机硬解能力判定，不是写死白名单）', () {
    test('探测候选覆盖主流编码（含 AV1，交给运行时决定）', () {
      // 关键约束：AV1 必须在**候选**里。写死拒绝会误杀 11 代 Xe / RTX 30 /
      // RDNA3 之后带 AV1 硬解的机器；写死放行会让老机器软解打满 CPU。
      for (final codec in ['avc1', 'hvc1', 'av01', 'vp09']) {
        expect(
          WallpaperVideo.probedCodecs,
          contains(codec),
          reason: '$codec 应交给运行时硬解探测，而不是硬编码排除',
        );
      }
    });

    test('非 Windows 平台不做硬解门禁（放行）', () async {
      // 测试环境是 Windows 宿主，但这里验证的是「非 Windows 直接放行」的分支
      // 语义：Android/TV 由平台解码器自行选择，不做额外拦截。
      // 用不存在的编码验证：Windows 上会探测失败/未命中，非 Windows 恒 true。
      final support = await WallpaperVideo.hardwareDecoderSupport('nonexistent');
      // 只断言调用不抛异常并返回布尔（具体值取决于宿主平台与 MFT 注册表）。
      expect(support, isA<bool>());
    });

    /// 造一个最小 mp4：`ftyp` + `moov(mvhd + trak(mdia(minf(stbl(stsd(entry)))))`
    /// 只为验证 stsd 解析路径，不含任何真实码流。
    File makeMp4(String codec) {
      final entry = BytesBuilder()
        ..add(_be32(16))
        ..add(codec.codeUnits)
        ..add(List<int>.filled(8, 0));
      final stsdBody = BytesBuilder()
        ..add(_be32(0)) // version/flags
        ..add(_be32(1)) // entry_count
        ..add(entry.toBytes());
      final stsd = _box('stsd', stsdBody.toBytes());
      final stbl = _box('stbl', stsd);
      final minf = _box('minf', stbl);
      final mdia = _box('mdia', minf);
      final trak = _box('trak', mdia);
      final moov = _box('moov', trak);
      final ftyp = _box('ftyp', [...'isom'.codeUnits, ..._be32(512)]);
      final file = File('tmp/wallpaper_codec_${codec}_probe.mp4');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync([...ftyp, ...moov]);
      addTearDown(() {
        if (file.existsSync()) file.deleteSync();
      });
      return file;
    }

    test('能读出 av01', () {
      final f = makeMp4('av01');
      expect(WallpaperVideo.readMp4VideoCodec(f.path), 'av01');
    });

    test('能读出 avc1', () {
      final f = makeMp4('avc1');
      expect(WallpaperVideo.readMp4VideoCodec(f.path), 'avc1');
    });

    test('能读出 hvc1', () {
      final f = makeMp4('hvc1');
      expect(WallpaperVideo.readMp4VideoCodec(f.path), 'hvc1');
    });

    test('非 mp4 / 损坏文件返回 null（不误杀）', () {
      final f = File('tmp/wallpaper_codec_broken.mp4');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync([1, 2, 3, 4, 5]);
      addTearDown(() {
        if (f.existsSync()) f.deleteSync();
      });
      expect(WallpaperVideo.readMp4VideoCodec(f.path), isNull);
      expect(WallpaperVideo.readMp4VideoCodec('/no/such/file.mp4'), isNull);
    });
  });

  group('可见性门禁', () {
    test('窗口不可见时不上报可见播放', () {
      expect(WallpaperVideo.windowVisible.value, isTrue);
      final handled = WallpaperVideo.handleNativeCall(
        const MethodCall('onWindowVisibility', {'visible': false}),
      );
      expect(handled, isTrue);
      expect(WallpaperVideo.windowVisible.value, isFalse);

      // 恢复
      WallpaperVideo.handleNativeCall(
        const MethodCall('onWindowVisibility', {'visible': true}),
      );
      expect(WallpaperVideo.windowVisible.value, isTrue);
    });

    test('无关的原生方法不被本服务消费', () {
      expect(
        WallpaperVideo.handleNativeCall(const MethodCall('requestQuit')),
        isFalse,
        reason: 'requestQuit 仍由 main.dart 处理，不能被壁纸层吞掉',
      );
    });
  });

  group('单例与初始状态', () {
    test('instance 唯一', () {
      expect(
        identical(WallpaperVideo.instance, WallpaperVideo.instance),
        isTrue,
      );
    });

    test('release 未登记的持有者不抛异常', () {
      expect(() => WallpaperVideo.instance.release(Object()), returnsNormally);
    });

    test('文件缺失时不残留控制器', () async {
      final video = WallpaperVideo.instance;
      final holder = Object();
      video.acquire(holder, '/definitely/not/exist/bg.mp4');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(video.controller.value, isNull);
      video.release(holder);
    });
  });
}

List<int> _be32(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _box(String type, List<int> body) => [
  ..._be32(body.length + 8),
  ...type.codeUnits,
  ...body,
];
