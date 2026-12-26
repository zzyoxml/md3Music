import 'dart:io';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../build_flags.dart';
import '../../providers/theme_provider.dart';
import '../services/wallpaper_video.dart';

/// 内置保底壁纸：用户未选择自定义背景图（或清除后）时作为默认背景。
const String kDefaultWallpaperAsset = 'assets/images/default_wallpaper.jpg';

/// 当前背景图的 ImageProvider，供页面底层壁纸使用。
/// 路径无效（未选/已删除/为视频）时回落内置默认壁纸。
ImageProvider backgroundImageProvider(
  ThemeProvider tp, {
  required int cacheWidth,
}) {
  final path = tp.backgroundImagePath;
  final file = (path != null && path.isNotEmpty) ? File(path) : null;
  if (file != null && !WallpaperVideo.isVideoPath(path) && file.existsSync()) {
    return ResizeImage(FileImage(file), width: cacheWidth);
  }
  return ResizeImage(
    const AssetImage(kDefaultWallpaperAsset),
    width: cacheWidth,
  );
}

/// 页面背景组件：背景素材（图片或本地 MP4 视频）+ 透明度 / 模糊调节
/// （主题背景色打底）。
///
/// 静止时由 MaterialApp.builder 绘制一份全局背景，透过透明的 Scaffold 显示；
/// 路由过渡期间临时在页面内绘制同源背景以遮住旧页面，转场结束即停止绘制，
/// 避免嵌套 Navigator 的多层壁纸叠加造成分区透明度不一致。
///
/// 开关关闭时返回空（保持页面原样）；开关开启时优先用用户选择的素材，
/// 无有效用户素材时回落到内置默认壁纸（始终有背景，避免"无背景"状态导致
/// 浅色模式配色异常）。
class AppBackground extends StatelessWidget {
  const AppBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final tp = context.watch<ThemeProvider>();
    // 判定用**用户开关**本身，不加"图片文件必须存在"的条件。
    //
    // 原因：`backgroundImageProvider` 在路径为空/失效时会**回落到内置默认壁纸**，
    // 即"开关开着但用户还没选图"是一个完全正常的状态，此时就该显示默认壁纸。
    //
    // ⚠️ 2026-10-11 曾在这里改用 `isBackgroundImageEffective`（额外要求文件存在），
    // 想解决"壁纸未生效时页签栏色带不一致"。**方向错了**：它把兜底壁纸在数据层
    // 整个废掉 —— 开关开 + 无图 ⇒ 桌面与Android 两侧都不再渲染任何壁纸层，
    // 页面回到不透明纯色。色带问题应在**渲染层**解决（各页顶部区域与主体
    // 用同一 provider / 同一 opacity），不该拿"不渲染"当解法。
    if (!tp.useBackgroundImage) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    final path = tp.backgroundImagePath;
    final isVideo = WallpaperVideo.isVideoPath(path);
    // 解码宽度按屏幕物理宽度限制：模糊背景无需超高分辨率，避免高分辨率
    // 照片全尺寸解码造成的内存峰值（低内存设备会闪退）。
    final screenWidth = MediaQuery.sizeOf(context).width *
        MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = screenWidth.round().clamp(540, 1440);
    final Widget content = isVideo
        ? WallpaperVideoHolder(path: path!, cacheWidth: cacheWidth)
        : Image(
            image: backgroundImageProvider(tp, cacheWidth: cacheWidth),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            gaplessPlayback: true,
          );
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 主题背景色打底：透明度调低时露出的是主题莫奈取色的背景色
          ColoredBox(color: colorScheme.surface),
          // 外层显式 Opacity 控制背景透明度（实时生效）
          Opacity(
            opacity: tp.backgroundOpacity,
            // 视频壁纸**不做高斯模糊**：模糊量每帧都要对整屏外部纹理重算一遍
            // 全屏高斯，在中低端 GPU 上是稳定掉帧源；而且 `ImageFiltered` 对
            // `Texture`（外部纹理）的采样依赖后端，部分平台根本不生效（表现为
            // "调了模糊没反应"）。图片路径保持原有模糊不变。
            child: isVideo
                ? content
                : ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: tvBlurSigma(tp.backgroundBlur),
                      sigmaY: tvBlurSigma(tp.backgroundBlur),
                    ),
                    child: content,
                  ),
          ),
        ],
      ),
    );
  }
}

/// 视频壁纸的持有者 + 渲染层：登记到 [WallpaperVideo] 单例，并按视频原始
/// 比例 `BoxFit.cover` 铺满父约束；未就绪 / 失败时铺内置默认壁纸。
///
/// 所有显示视频壁纸的地方（全局背景层、车机底栏、设置页预览）都用它：
/// 持有者登记只有这一处实现，且各层共享同一个控制器与同一块纹理（不会
/// 因为多层壁纸各开一路解码器）。
class WallpaperVideoHolder extends StatefulWidget {
  const WallpaperVideoHolder({
    super.key,
    required this.path,
    required this.cacheWidth,
  });

  /// 视频文件绝对路径。
  final String path;

  /// 未就绪时回落默认壁纸的解码宽度（与图片壁纸同口径）。
  final int cacheWidth;

  @override
  State<WallpaperVideoHolder> createState() => _WallpaperVideoHolderState();
}

class _WallpaperVideoHolderState extends State<WallpaperVideoHolder> {
  /// 本层在 [WallpaperVideo] 里的持有者身份。
  final Object _holder = Object();

  @override
  void initState() {
    super.initState();
    WallpaperVideo.instance.acquire(_holder, widget.path);
  }

  @override
  void didUpdateWidget(WallpaperVideoHolder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      WallpaperVideo.instance.acquire(_holder, widget.path);
    }
  }

  @override
  void dispose() {
    WallpaperVideo.instance.release(_holder);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerController?>(
      valueListenable: WallpaperVideo.instance.controller,
      builder: (context, controller, _) {
        final usable = controller != null &&
            controller.value.isInitialized &&
            !controller.value.hasError;
        if (!usable) {
          // 初始化中 / 失败：先铺内置默认壁纸，避免露出纯主题色或黑屏。
          return Image(
            image: ResizeImage(
              const AssetImage(kDefaultWallpaperAsset),
              width: widget.cacheWidth,
            ),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            gaplessPlayback: true,
          );
        }
        final size = controller.value.size;
        // 与动态封面同一铺法：按视频原始尺寸布局后整体 cover 裁切，
        // 避免 Texture 被拉伸变形（壁纸窗口比例与视频比例通常不同）。
        return ClipRect(
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: VideoPlayer(controller),
            ),
          ),
        );
      },
    );
  }
}
