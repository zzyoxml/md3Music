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
  public void updatesAfterDismissalAreDroppedUntilPlaybackStarts() {
    gate.onDismissed(false);
    assertTrue(gate.blocksUpdate(false));
    assertTrue(gate.blocksUpdate(false));
    assertFalse(gate.blocksUpdate(true));
    assertFalse(gate.blocksUpdate(false));
  }

  @Test
  public void fadeOutAfterDismissalDoesNotCountAsNewPlayback() {
    gate.onDismissed(true);
    assertTrue(gate.blocksUpdate(true));
    assertTrue(gate.blocksUpdate(false));
    assertFalse(gate.blocksUpdate(true));
  }
}
