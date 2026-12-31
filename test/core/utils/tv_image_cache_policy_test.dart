// tv: TV 构建的解码图片缓存上限（低内存 32 位 TV 设备内存治理）。
// 非 TV 变体走 default 分支断言「不改写 Flutter 默认」，同一文件两种变体都能跑。
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/build_flags.dart';
import 'package:md3music/core/utils/image_cache_policy.dart';

void main() {
  test('applyImageCachePolicy 仅 TV 构建收紧 ImageCache 上限', () {
    final cache = ImageCache();
    final defaultMaxEntries = cache.maximumSize;
    final defaultMaxBytes = cache.maximumSizeBytes;

    applyImageCachePolicy(cache: cache);

    if (kTvBuild) {
      expect(cache.maximumSize, kTvImageCacheMaxEntries);
      expect(cache.maximumSizeBytes, kTvImageCacheMaxBytes);
      expect(kTvImageCacheMaxBytes, lessThan(defaultMaxBytes));
    } else {
      expect(cache.maximumSize, defaultMaxEntries);
      expect(cache.maximumSizeBytes, defaultMaxBytes);
    }
  });
}
