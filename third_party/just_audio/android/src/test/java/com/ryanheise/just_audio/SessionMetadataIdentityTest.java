package com.ryanheise.just_audio;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import androidx.media3.common.MediaMetadata;
import org.junit.Test;

public class SessionMetadataIdentityTest {
  private static MediaMetadata song(String title, String artist) {
    return new MediaMetadata.Builder().setTitle(title).setArtist(artist).build();
  }

  @Test
  public void generationKeepsIncreasingAndRejectsOlderTasks() {
    long older = SessionMetadataGeneration.next();
    long newer = SessionMetadataGeneration.next();
    assertTrue(newer > older);
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(newer, older));
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(newer, newer));
    assertFalse(SessionMetadataGeneration.isAcceptedByWatermark(older, newer));
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(0, newer));
  }

  @Test
  public void lateWriteOfPreviousSongIsRejected() {
    assertFalse(AudioPlayer.matchesSongKey("new", "old", "Old", "x", song("New", "y")));
  }

  @Test
  public void currentSongIsAcceptedEvenWhenTitleShowsLyric() {
    assertTrue(AudioPlayer.matchesSongKey("new", "new", "New", "y", song("lyric line", "y")));
  }

  @Test
  public void newSongIsAcceptedOnPrewrittenOldItem() {
    assertTrue(AudioPlayer.matchesSongKey("old", "new", "New", "y", song("New", "y")));
  }

  @Test
  public void mediaIdFollowsAndroidStandardExceptOnVivo() {
    assertEquals("song-1", AudioPlayer.resolveMediaId(null, "song-1", false));
    assertEquals("", AudioPlayer.resolveMediaId(null, "song-1", true));
    assertEquals("", AudioPlayer.resolveMediaId(null, null, false));
    assertEquals("explicit", AudioPlayer.resolveMediaId("explicit", "song-1", false));
  }
}
