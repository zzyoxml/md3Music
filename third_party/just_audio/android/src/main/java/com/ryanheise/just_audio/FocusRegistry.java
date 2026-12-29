package com.ryanheise.just_audio;

import androidx.annotation.Nullable;

/**
 * MD3Music fork（P1-1 / D4）：进程级音频焦点归属注册表。
 *
 * <p>焦点持有者始终是「配置了 handleAudioFocus 且真正起播的主播放器」；交叉淡化的
 * 辅播放器（aux）不申请焦点。owner 认领只在现 owner 为空 / 未播放 / 未持焦点时
 * 替换，避免双 isolate 下 idle 的 main 覆盖正在播的引擎。
 *
 * <p>自愈判据统一读 owner 实例的真实焦点状态；无 owner 时视为「焦点在手」，不误触
 * 自愈。D2b：active=aux 失焦后再次播放时，由 owner 代发一次「只申请焦点、不改
 * playWhenReady」的请求。
 */
public final class FocusRegistry {

  private FocusRegistry() {}

  /** 当前焦点 owner（主播放器）；辅助播放器不认领。 */
  @Nullable private static volatile AudioPlayer focusOwner;

  /**
   * 尝试认领焦点 owner。仅接受配置了 handleAudioFocus 的实例；现 owner 仍在播且
   * 持焦点时不替换（防双 isolate idle main 覆盖在播引擎）。
   */
  public static void tryClaimOwner(AudioPlayer player) {
    if (player == null || !player.isFocusManaged()) {
      return;
    }
    final AudioPlayer current = focusOwner;
    if (current != null && current != player
        && current.isReallyPlaying() && current.ownerHasAudioFocus()) {
      return;
    }
    focusOwner = player;
  }

  /** 释放焦点 owner（仅当仍指向本实例时清空，避免误清新 owner）。 */
  public static void clearOwner(AudioPlayer player) {
    if (focusOwner == player) {
      focusOwner = null;
    }
  }

  /** 当前实例是否为焦点 owner。 */
  public static boolean isOwner(@Nullable AudioPlayer player) {
    return player != null && player == focusOwner;
  }

  /**
   * 读取焦点持有状态：一律读 owner 实例的真实账本；无 owner 返回 true（不误触
   * 自愈）。调用方需保证在应用主线程执行（ExoPlayerImpl.hasAudioFocus 带线程校验）。
   */
  public static boolean hasAudioFocusFor(@Nullable AudioPlayer player) {
    final AudioPlayer owner = focusOwner;
    if (owner == null) {
      return true;
    }
    return owner.ownerHasAudioFocus();
  }

  /**
   * D2b：owner 代发一次「只申请焦点、不改 pwr」的请求。owner 不存在或已持焦点时
   * 空操作；active=aux 失焦后再次播放由 Dart 侧触发。
   */
  public static void reacquireOwnerFocus() {
    final AudioPlayer owner = focusOwner;
    if (owner == null) {
      return;
    }
    if (!owner.ownerHasAudioFocus()) {
      owner.requestOwnerFocusOnly();
    }
  }
}
