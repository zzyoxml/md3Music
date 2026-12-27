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
  private boolean waitingForPause;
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

  /**
   * The user dismissed the notification.
   *
   * @param playing Whether the player is still playing, e.g. while the pause fades out.
   */
  void onDismissed(boolean playing) {
    dismissed = true;
    waitingForPause = playing;
    seenPosted = false;
  }

  /** Returns whether an update must be dropped. Playback that starts anew ends the dismissal. */
  boolean blocksUpdate(boolean playing) {
    if (!dismissed) {
      return false;
    }
    if (!playing) {
      waitingForPause = false;
      return true;
    }
    if (waitingForPause) {
      return true;
    }
    dismissed = false;
    return false;
  }
}
