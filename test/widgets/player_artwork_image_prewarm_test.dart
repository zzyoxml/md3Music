import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/artwork_quality_gate.dart';
import 'package:md3music/core/utils/artwork_url.dart';
import 'package:md3music/widgets/player_artwork_image.dart';
import 'package:md3music/widgets/smart_artwork_image.dart';

/// 飞行封面**纹理预热**（真机定案的笔 A）的回归测试。
///
/// 这条线的成败只取决于一件事：**预热用的 provider 必须与飞行层同一个缓存键**。
/// 键一旦不同，预热就只是「多解一张没人用的大图」，而转场里该付的上传照付——
/// 数字上表现为日志打了 `prewarm ok` 但 `worst` 的 GPU 位原地不动（上一轮阴影预热
/// 就是这么被否证的）。所以这里不测「有没有画」，测「键对不对、该不该画」。
void main() {
  setUp(() {
    artworkHighResolutionAllowed.value = false;
    artwork400OnlyEnabled.value = false;
  });
  tearDown(() {
    artworkHighResolutionAllowed.value = false;
    artwork400OnlyEnabled.value = false;
  });

  const url = 'https://cdn.example.com/cover.jpg';

  ImageProvider<Object>? providerFor(double width, double dpr) =>
      coverPrewarmProviderFor(
        artworkUri: url,
        settledLogicalWidth: width,
        devicePixelRatio: dpr,
      );

  group('播放页高清封面 URL', () {
    const low =
        'https://imge.kugou.com/stdmusic/400/20250619/20250619063312370660.jpg';
    const high =
        'https://imge.kugou.com/stdmusic/1440/20250619/20250619063312370660.jpg';

    test('酷狗 400 档升到 1440，其他 host / 无尺寸段 / 更高档不动', () {
      expect(playerArtworkDisplayUri(low), high);
      expect(
        playerArtworkDisplayUri(low.replaceFirst('imge.', 'imgessl.')),
        high.replaceFirst('imge.', 'imgessl.'),
      );
      expect(
        playerArtworkDisplayUri(low, highResolution: false),
        low,
      );
      expect(
        playerArtworkDisplayUri(
          'https://imge.kugou.com/stdmusic/20250619/a.jpg',
        ),
        'https://imge.kugou.com/stdmusic/20250619/a.jpg',
      );
      expect(
        playerArtworkDisplayUri(
          'https://imge.kugou.com/stdmusic/2000/20250619/a.jpg',
        ),
        'https://imge.kugou.com/stdmusic/2000/20250619/a.jpg',
      );
      expect(playerArtworkDisplayUri(url), url);
      expect(
        playerArtworkDisplayUri('local:///sdcard/Music/a.mp3'),
        'local:///sdcard/Music/a.mp3',
      );
    });

    test('预热/就绪探测跟随音频 ready 门控：未 ready 用 400，ready 后升 1440', () {
      ImageProvider<Object>? provider() => coverPrewarmProviderFor(
            artworkUri: low,
            settledLogicalWidth: 336,
            devicePixelRatio: 3,
          );
      expect(
        provider(),
        ResizeImage.resizeIfNeeded(1024, null, CachedNetworkImageProvider(low)),
      );
      // 音频 ready 后播放页组件会升级 1440：预热必须同档，否则缓存键错档 = 白预热。
      artworkHighResolutionAllowed.value = true;
      expect(
        provider(),
        ResizeImage.resizeIfNeeded(1024, null, CachedNetworkImageProvider(high)),
      );
      // 用户开「仅 400」时组件回 400，预热跟着回 400。
      artwork400OnlyEnabled.value = true;
      expect(
        provider(),
        ResizeImage.resizeIfNeeded(1024, null, CachedNetworkImageProvider(low)),
      );
    });

    test('占位预热只服务 Android 高清装载期：gate 关闭 / Windows 都不需要', () async {
      String? placeholderKey() => coverPrewarmKeyFor(
            artworkUri: low,
            settledLogicalWidth: 336,
            devicePixelRatio: 3,
            lowResPlaceholder: true,
          );
      // gate=false：主请求就是 400，无独立占位键。
      expect(placeholderKey(), isNull);
      expect(
        coverPrewarmProviderFor(
          artworkUri: low,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
          lowResPlaceholder: true,
        ),
        isNull,
      );
      expect(
        await prewarmPlayerArtworkTexture(
          artworkUri: low,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
          lowResPlaceholder: true,
        ),
        'skip:placeholder-not-needed',
      );
      // gate=true：主请求 1440，占位图是 400 源 + 同档位。
      artworkHighResolutionAllowed.value = true;
      expect(placeholderKey(), '$low@1024');
      expect(
        coverPrewarmProviderFor(
          artworkUri: low,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
          lowResPlaceholder: true,
        ),
        ResizeImage.resizeIfNeeded(1024, null, CachedNetworkImageProvider(low)),
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: low,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        '$high@1024',
      );
      // Windows 组件高清装载不画 400 占位图 → 不预热占位键。
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(placeholderKey(), isNull);
    });

    testWidgets('组件先请求 400，音频 ready 后才升级 1440；小封面不升级', (
      tester,
    ) async {
      const artwork =
          'https://imge.kugou.com/stdmusic/400/20250619/a.jpg';
      const hdArtwork =
          'https://imge.kugou.com/stdmusic/1440/20250619/a.jpg';

      Future<void> pump({bool highResolution = true}) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: PlayerArtworkImage(
              artworkUri: artwork,
              highResolution: highResolution,
            ),
          ),
        );
      }

      await pump();
      CachedNetworkImage image() =>
          tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(image().imageUrl, artwork);

      artworkHighResolutionAllowed.value = true;
      await tester.pump();
      expect(image().imageUrl, hdArtwork);

      artwork400OnlyEnabled.value = true;
      await tester.pump();
      expect(image().imageUrl, artwork);

      artwork400OnlyEnabled.value = false;
      await tester.pump();
      expect(image().imageUrl, hdArtwork);

      await pump(highResolution: false);
      expect(image().imageUrl, artwork);
    });
  });

  group('Windows 默认直取 1440（安卓规则不变）', () {
    const low =
        'https://imge.kugou.com/stdmusic/400/20250619/20250619063312370660.jpg';
    const high =
        'https://imge.kugou.com/stdmusic/1440/20250619/20250619063312370660.jpg';

    test('解析器：Windows {size}/400 直接给 1440，Android 保持 400/200', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(
        resolveArtworkUriForPlatform(
          'https://imge.kugou.com/stdmusic/{size}/a.jpg',
          fallbackSize: 400,
        ),
        'https://imge.kugou.com/stdmusic/1440/a.jpg',
      );
      expect(resolveArtworkUriForPlatform(low), high);
      expect(playerArtworkLowResolutionUri(high), low);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(
        resolveArtworkUriForPlatform(
          'https://imge.kugou.com/stdmusic/{size}/a.jpg',
          fallbackSize: 200,
        ),
        'https://imge.kugou.com/stdmusic/200/a.jpg',
      );
      expect(resolveArtworkUriForPlatform(low), low);
    });

    test('预热：Windows 用 1440 档；开启 400 开关时降回 400', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final provider = coverPrewarmProviderFor(
        artworkUri: low,
        settledLogicalWidth: 336,
        devicePixelRatio: 3,
      );
      expect(
        provider,
        ResizeImage.resizeIfNeeded(
          1024,
          null,
          CachedNetworkImageProvider(high),
        ),
      );
      artwork400OnlyEnabled.value = true;
      final lowProvider = coverPrewarmProviderFor(
        artworkUri: low,
        settledLogicalWidth: 336,
        devicePixelRatio: 3,
      );
      expect(
        lowProvider,
        ResizeImage.resizeIfNeeded(
          1024,
          null,
          CachedNetworkImageProvider(low),
        ),
      );
    });

    testWidgets('组件：Windows 首帧直接请求 1440，不再先用 400 占位', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
      const artwork =
          'https://imge.kugou.com/stdmusic/400/20250619/a.jpg';
      const hdArtwork =
          'https://imge.kugou.com/stdmusic/1440/20250619/a.jpg';
      Future<void> pump({bool highResolution = true}) async {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: PlayerArtworkImage(
              artworkUri: artwork,
              highResolution: highResolution,
            ),
          ),
        );
      }

      await pump();
      CachedNetworkImage image() =>
          tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
      // 音频 ready 门控仍为 false，Windows 也必须首帧直接取 1440。
      expect(artworkHighResolutionAllowed.value, isFalse);
      expect(image().imageUrl, hdArtwork);
      final placeholder = image().placeholder!(
        tester.element(find.byType(CachedNetworkImage)),
        '',
      );
      expect(placeholder, isNot(isA<Image>()),
          reason: 'Windows 加载期间不能先请求并显示 400 占位图');

      // 小封面（highResolution: false）在 Windows 也统一 1440。
      await pump(highResolution: false);
      expect(image().imageUrl, hdArtwork);

      artwork400OnlyEnabled.value = true;
      await tester.pump();
      expect(image().imageUrl, artwork);
      artwork400OnlyEnabled.value = false;
      await tester.pump();
      expect(image().imageUrl, hdArtwork);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('缩略图 SmartArtworkImage：Windows 直接请求 1440，Android 仍 400', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SmartArtworkImage(artworkUri: low, size: 52),
        ),
      );
      NetworkImage networkOf() {
        ImageProvider provider = tester.widget<Image>(find.byType(Image)).image;
        if (provider is ResizeImage) provider = provider.imageProvider;
        return provider as NetworkImage;
      }

      expect(networkOf().url, high);

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SmartArtworkImage(
            key: const ValueKey('android-smart'),
            artworkUri: low,
            size: 52,
          ),
        ),
      );
      expect(networkOf().url, low);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('缓存键必须与飞行层逐位相同', () {
    test('在线封面：336 逻辑宽 × dpr 3 → 档位 1024，与 resizeIfNeeded 同键', () {
      // 飞行层是 `CachedNetworkImage(memCacheWidth: tier)`，octo_image 内部落成
      // `ResizeImage.resizeIfNeeded(memCacheWidth, memCacheHeight, provider)`；
      // 期望值必须用**同一个工厂**构造，否则测的是我的抄写而不是行为。
      final expected =
          ResizeImage.resizeIfNeeded(1024, null, CachedNetworkImageProvider(url));
      expect(providerFor(336, 3), expected);
    });

    test('同档不同宽度共用一份解码结果', () {
      // 相邻尺寸归进同一档是本组件的既有约定（[_decodeTiers]），
      // 预热也必须按档走，否则每首歌都可能多解一份不同宽度的图。
      expect(providerFor(340, 3), providerFor(336, 3));
    });

    test('跨档必须换键（说明档位真的进了缓存键，不是常量）', () {
      expect(providerFor(250, 3), isNot(providerFor(336, 3))); // 768 vs 1024
    });

    test('dpr 异常时按 1.0 解，绝不按 0 解出空图', () {
      // ResizeImage 的目标为 0 会解出空图，飞行层会拿到一张看不见的封面。
      expect(providerFor(336, 0), ResizeImage.resizeIfNeeded(384, null, CachedNetworkImageProvider(url)));
      expect(providerFor(336, double.nan), providerFor(336, 1));
      expect(providerFor(double.nan, 3), providerFor(200, 3));
    });

    testWidgets('端到端：与 PlayerArtworkImage 真正渲染出来的那个 provider 同键', (
      tester,
    ) async {
      // 上面几条用的是「我也调 resizeIfNeeded」的期望值，本质是自证。
      // 这一条把真组件摆上去，读它实际交给 Image 的 provider 来对照：
      // 缓存键由 octo_image 把 memCacheWidth 转成 ResizeImage 这条链路
      // 只要哪天上游改了（policy / allowUpscaling / 参数顺序），这里就会先红。
      const width = 336.0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 3.0),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                height: width,
                child: PlayerArtworkImage(
                  artworkUri: url,
                  fallbackFilePath: null,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
        ),
      );
      final rendered = tester.widget<Image>(find.byType(Image)).image;
      expect(
        coverPrewarmProviderFor(
          artworkUri: url,
          settledLogicalWidth: width,
          devicePixelRatio: 3.0,
        ),
        rendered,
        reason: '预热键与渲染键不同 = 白解一份大图，转场里那笔上传照付',
      );

      // 切歌后音频 ready（gate=true）组件升 1440：预热键必须同步升到 1440 档。
      const kugouLow =
          'https://imge.kugou.com/stdmusic/400/20250619/20250619063312370660.jpg';
      artworkHighResolutionAllowed.value = true;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 3.0),
            child: Center(
              child: SizedBox(
                width: width,
                height: width,
                child: PlayerArtworkImage(
                  key: const ValueKey('gate-true'),
                  artworkUri: kugouLow,
                  fallbackFilePath: null,
                  fit: BoxFit.cover,
                ),
              ),
            ),
          ),
        ),
      );
      const kugouHigh =
          'https://imge.kugou.com/stdmusic/1440/20250619/20250619063312370660.jpg';
      final hdImage = tester.widget<CachedNetworkImage>(
        find.byType(CachedNetworkImage),
      );
      expect(hdImage.imageUrl, kugouHigh);
      expect(hdImage.memCacheWidth, 1024);
      final hdPrewarm =
          coverPrewarmProviderFor(
                artworkUri: kugouLow,
                settledLogicalWidth: width,
                devicePixelRatio: 3.0,
              )
              as ResizeImage;
      expect(hdPrewarm.width, hdImage.memCacheWidth, reason: '预热与渲染必须同解码档');
      expect(
        (hdPrewarm.imageProvider as CachedNetworkImageProvider).url,
        hdImage.imageUrl,
        reason: '音频 ready 后组件请求 1440，预热若还停在 400 就是错档白预热',
      );
      // Android 高清装载期间的 400 占位图键（_originalNetworkCover）也同档可预热。
      final placeholderPrewarm =
          coverPrewarmProviderFor(
                artworkUri: kugouLow,
                settledLogicalWidth: width,
                devicePixelRatio: 3.0,
                lowResPlaceholder: true,
              )
              as ResizeImage;
      expect(placeholderPrewarm.width, hdImage.memCacheWidth);
      expect(
        (placeholderPrewarm.imageProvider as CachedNetworkImageProvider).url,
        kugouLow,
      );
      final placeholder = hdImage.placeholder!(
        tester.element(find.byType(CachedNetworkImage)),
        '',
      );
      expect(placeholder, isA<Image>(), reason: 'Android 高清装载期先画 400 占位图');
    });

    testWidgets('decodeLogicalWidth：暂停态 0.85× 视觉盒子仍按布局满尺寸解码', (
      tester,
    ) async {
      // 布局 400 × dpr 2 = 800 → 1024 档；若按 0.85× 视觉盒子（340 × 2 = 680）
      // 就掉到 768 档，落地换手时播放页真实封面（1024 档）无法命中。
      const layoutWidth = 400.0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 2.0),
            child: Center(
              child: SizedBox(
                width: layoutWidth * 0.85,
                height: layoutWidth * 0.85,
                child: PlayerArtworkImage(
                  artworkUri: url,
                  fallbackFilePath: null,
                  fit: BoxFit.cover,
                  decodeLogicalWidth: layoutWidth,
                ),
              ),
            ),
          ),
        ),
      );
      final rendered =
          tester.widget<Image>(find.byType(Image)).image as ResizeImage;
      expect(rendered.width, 1024);
    });

    test('不该预热的源一律返回 null，而不是解一份不同键的图', () {
      expect(coverPrewarmProviderFor(
          artworkUri: null, settledLogicalWidth: 336, devicePixelRatio: 3), isNull);
      expect(coverPrewarmProviderFor(
          artworkUri: '', settledLogicalWidth: 336, devicePixelRatio: 3), isNull);
      // 内嵌封面的字节在 PlayerArtworkImage 的 State 里异步提取，外部拿不到同一份
      // bytes → 凑不出同一个 MemoryImage 键，明确不预热。
      expect(coverPrewarmProviderFor(
          artworkUri: 'local:///sdcard/Music/a.mp3',
          settledLogicalWidth: 336,
          devicePixelRatio: 3), isNull);
      expect(coverPrewarmProviderFor(
          artworkUri: 'content://media/external/audio/albumart/1',
          settledLogicalWidth: 336,
          devicePixelRatio: 3), isNull);
      expect(coverPrewarmProviderFor(
          artworkUri: 'file:///does/not/exist.jpg',
          settledLogicalWidth: 336,
          devicePixelRatio: 3), isNull);
    });
  });

  group('prewarm 必须自带成败与原因', () {
    // 上一轮的阴影预热静默执行，判「无效」时连它到底跑没跑都没证据。
    // 这里只测**不走网络**的分支：skip 的三种原因必须能互相区分。
    test('无 uri / 内嵌源 / 文件不存在，三种 skip 各说各话', () async {
      expect(
        await prewarmPlayerArtworkTexture(
            artworkUri: null, settledLogicalWidth: 336, devicePixelRatio: 3),
        'skip:no-uri',
      );
      expect(
        await prewarmPlayerArtworkTexture(
            artworkUri: 'content://media/external/audio/albumart/1',
            settledLogicalWidth: 336,
            devicePixelRatio: 3),
        'skip:embedded-source',
      );
      expect(
        await prewarmPlayerArtworkTexture(
            artworkUri: 'file:///does/not/exist.jpg',
            settledLogicalWidth: 336,
            devicePixelRatio: 3),
        'skip:file-missing',
      );
    });
  });

  group('预热键（供协调器去重 / 重试）', () {
    test('无 uri / 内嵌源 / 不存在文件拿不到键', () {
      expect(
        coverPrewarmKeyFor(
          artworkUri: null,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        isNull,
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: '',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        isNull,
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: 'local:///sdcard/Music/a.mp3',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        isNull,
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: 'content://media/external/audio/albumart/1',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        isNull,
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: 'file:///does/not/exist.jpg',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        ),
        isNull,
      );
    });

    test('键 = URL@档位：同档不同宽同键，跨档换键，与 provider 同源', () {
      final key = coverPrewarmKeyFor(
        artworkUri: url,
        settledLogicalWidth: 336,
        devicePixelRatio: 3,
      );
      expect(key, '$url@1024');
      expect(
        coverPrewarmKeyFor(
          artworkUri: url,
          settledLogicalWidth: 340,
          devicePixelRatio: 3,
        ),
        key,
      );
      expect(
        coverPrewarmKeyFor(
          artworkUri: url,
          settledLogicalWidth: 250,
          devicePixelRatio: 3,
        ),
        '$url@768',
      );
      final provider = coverPrewarmProviderFor(
        artworkUri: url,
        settledLogicalWidth: 336,
        devicePixelRatio: 3,
      ) as ResizeImage;
      expect(provider.width, 1024);
      expect(key, '$url@${provider.width}');
    });
  });
}
