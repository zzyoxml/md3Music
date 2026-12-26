import 'package:flutter/foundation.dart';

/// 播放页高清封面的全局门控。
///
/// 音频源开始装载时关闭，平台处理态进入 ready（加载完成且不再缓冲）后才打开。
/// 封面据此先显示接口下发的 400 档，避免高清大图与歌曲启动/缓冲争抢带宽。
/// 已完成升级的封面不因后续缓冲降回 400；持续弱网导致高清请求失败时，
/// 由封面组件自行回退到原始 400 档。
final ValueNotifier<bool> artworkHighResolutionAllowed = ValueNotifier<bool>(
  false,
);

/// 用户设置：播放页也强制使用接口下发的 400 档，默认关闭。
/// 缩略图始终为 400 档，不受此开关影响。
final ValueNotifier<bool> artwork400OnlyEnabled = ValueNotifier<bool>(false);
