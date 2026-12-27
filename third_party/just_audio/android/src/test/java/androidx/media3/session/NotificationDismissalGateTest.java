package androidx.media3.session;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class NotificationDismissalGateTest {

  private final NotificationDismissalGate gate = new NotificationDismissalGate();

  @Test
  public void notificationThatDisappearsAfterBeingShownWasSwipedAway() {
    assertFalse(gate.isSwipedAway(true));
    assertTrue(gate.isSwipedAway(false));
  }

  @Test
  public void notificationNotYetPostedIsNotTreatedAsSwipedAway() {
    assertFalse(gate.isSwipedAway(false));
  }

  @Test
  public void notificationRemovedByTheAppIsNotTreatedAsSwipedAway() {
    gate.isSwipedAway(true);
    gate.onRemoved();
    assertFalse(gate.isSwipedAway(false));
  }

  @Test
  public void playerStateAloneDoesNotEndTheDismissal() {
    // The swipe also hit the play button: the player starts and is paused again.
    gate.onDismissed();
    assertTrue(gate.blocksUpdate(false));
    assertTrue(gate.blocksUpdate(true));
    assertTrue(gate.blocksUpdate(false));
  }

  @Test
  public void playbackRequestedByTheAppEndsTheDismissal() {
    gate.onDismissed();
    assertTrue(gate.onPlaybackRequested());
    assertTrue(gate.blocksUpdate(false));
    assertFalse(gate.blocksUpdate(true));
    assertFalse(gate.blocksUpdate(false));
    assertFalse(gate.onPlaybackRequested());
  }

  @Test
  public void playbackRequestedBeforeTheDismissalDoesNotEndIt() {
    gate.onPlaybackRequested();
    gate.onDismissed();
    assertTrue(gate.blocksUpdate(true));
  }
}
