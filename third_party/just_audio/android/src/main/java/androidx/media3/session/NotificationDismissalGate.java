package androidx.media3.session;

/**
 * MD3Music fork: decides whether an update may publish the media notification after the user swiped
 * it away.
 *
 * <p>The delete intent reaches the app some time after the swipe. Updates that follow a pause (state,
 * buttons, artwork) arrive in between and would bring the notification back.
 */
/* package */ final class NotificationDismissalGate {

  private boolean dismissed;
  private boolean playbackRequested;
  private boolean seenPosted;

  /**
   * Returns whether the notification was on display before and is gone now, without the app having
   * removed it. A notification that was never seen may simply not have been posted yet.
   */
  boolean isSwipedAway(boolean posted) {
    if (posted) {
      seenPosted = true;
      return false;
    }
    return seenPosted;
  }

  /** The app removed the notification itself. */
  void onRemoved() {
    seenPosted = false;
  }

  /** The user dismissed the notification. */
  void onDismissed() {
    dismissed = true;
    playbackRequested = false;
    seenPosted = false;
  }

  /**
   * The app started playback after the dismissal. Returns whether the notification was dismissed.
   *
   * <p>The player state alone is no proof of that: it may lag behind, keep playing while a pause
   * fades out, or start for a moment because the swipe also hit the play button.
   */
  boolean onPlaybackRequested() {
    playbackRequested = true;
    return dismissed;
  }

  /** Returns whether an update must be dropped. */
  boolean blocksUpdate(boolean playing) {
    if (dismissed && playbackRequested && playing) {
      dismissed = false;
    }
    return dismissed;
  }
}
