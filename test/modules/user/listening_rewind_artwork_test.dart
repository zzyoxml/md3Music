import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/user/listening_rewind/listening_rewind.dart';
import 'package:md3music/modules/user/listening_rewind/listening_rewind_artwork.dart';

void main() {
  ListeningRewind buildRewind() {
    final range = ListeningRewindRange.of(
      ListeningRewindPeriod.year,
      DateTime(2026, 1, 10),
      year: 2025,
    );
    final onlineA = ListeningTrack(
      key: '歌A',
      title: '歌A',
      artist: '甲',
      album: '专辑A',
      artwork: null,
      songId: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    );
    final onlineB = ListeningTrack(
      key: '歌B',
      title: '歌B',
      artist: '乙',
      album: '专辑B',
      artwork: 'stale-cover',
      songId: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    );
    final local = ListeningTrack(
      key: '本地曲',
      title: '本地曲',
      artist: '甲',
      album: '专辑A',
      artwork: null,
      songId: 'local_0001',
    );
    final summary = ListeningSummary(
      milliseconds: 900000,
      plays: 10,
      tracks: [
        ListeningTrackTotal(track: onlineA, milliseconds: 400000, plays: 5),
        ListeningTrackTotal(track: onlineB, milliseconds: 300000, plays: 3),
        ListeningTrackTotal(track: local, milliseconds: 200000, plays: 2),
      ],
      artists: const {'甲': 600000, '乙': 300000},
      artistArtwork: const {'甲': null, '乙': 'stale-cover'},
      days: const {'2025-01-02': 900000},
    );
    return ListeningRewind.compute(
      range: range,
      summary: summary,
      previousMilliseconds: 0,
      replay: ListeningReplay(onlineA, DateTime(2025, 1, 2), 5),
      year: ListeningYearDetails(
        firstPlay: ListeningFirstPlay(local, DateTime(2025, 1, 2)),
      ),
    );
  }

  test('缺失封面由历史与在线详情补全，并回写到歌曲/歌手/专辑/单曲循环/第一首', () async {
    final fetched = <String>[];
    final resolver = ListeningRewindArtworkResolver(
      historyLoader: () async => [
        Song(
          id: 'local_0001',
          title: '本地曲',
          artist: '甲',
          album: '专辑A',
          duration: const Duration(minutes: 3),
          artworkUri: 'history-local',
        ),
        Song(
          id: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          title: '歌B',
          artist: '乙',
          album: '专辑B',
          duration: const Duration(minutes: 3),
          artworkUri: 'history-b',
        ),
      ],
      detailsFetcher: (hashes) async {
        fetched.addAll(hashes);
        return const {
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa': 'online-a',
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb': 'online-b',
        };
      },
      songCoverSearcher: (title, artist) async => null,
      artistAvatarFetcher: (name) async => 'avatar-$name',
      onlineEnabled: () => true,
    );

    final enriched = await resolver.enrich(buildRewind());
    expect(fetched, [
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
    ]);
    final tracks = {
      for (final total in enriched.summary.tracks)
        total.track.title: total.track.artwork,
    };
    expect(tracks['歌A'], 'online-a');
    expect(tracks['歌B'], 'online-b');
    expect(tracks['本地曲'], 'history-local');
    expect(enriched.summary.artistArtwork['甲'], 'avatar-甲');
    expect(enriched.summary.artistArtwork['乙'], 'avatar-乙');
    final albums = {for (final a in enriched.topAlbums) a.album: a.artwork};
    expect(albums['专辑A'], 'online-a');
    expect(albums['专辑B'], 'online-b');
    expect(enriched.replay?.track.artwork, 'online-a');
    expect(enriched.year?.firstPlay?.track.artwork, 'history-local');
  });

  test('离线时仅用历史兜底，在线失败不影响原有封面', () async {
    var detailsCalled = false;
    final resolver = ListeningRewindArtworkResolver(
      historyLoader: () async => [
        Song(
          id: 'local_0001',
          title: '本地曲',
          artist: '甲',
          album: '专辑A',
          duration: const Duration(minutes: 3),
          artworkUri: 'history-local',
        ),
      ],
      detailsFetcher: (hashes) async {
        detailsCalled = true;
        throw StateError('network down');
      },
      songCoverSearcher: (title, artist) async =>
          title == '歌A' ? 'search-cover-a' : null,
      artistAvatarFetcher: (name) async => null,
      onlineEnabled: () => true,
    );
    final enriched = await resolver.enrich(buildRewind());
    expect(detailsCalled, isTrue);
    final tracks = {
      for (final total in enriched.summary.tracks)
        total.track.title: total.track.artwork,
    };
    expect(tracks['歌A'], 'search-cover-a');
    expect(tracks['歌B'], 'stale-cover');
    expect(tracks['本地曲'], 'history-local');
    expect(enriched.summary.artistArtwork['甲'], 'search-cover-a');
    expect(enriched.summary.artistArtwork['乙'], 'stale-cover');

    detailsCalled = false;
    var avatarCalled = false;
    var searchCalled = false;
    final offline = ListeningRewindArtworkResolver(
      historyLoader: () async => throw StateError('prefs failed'),
      detailsFetcher: (hashes) async {
        detailsCalled = true;
        return const {};
      },
      songCoverSearcher: (title, artist) async {
        searchCalled = true;
        return null;
      },
      artistAvatarFetcher: (name) async {
        avatarCalled = true;
        return null;
      },
      onlineEnabled: () => false,
    );
    final unchanged = await offline.enrich(buildRewind());
    expect(detailsCalled, isFalse);
    expect(searchCalled, isFalse);
    expect(avatarCalled, isFalse);
    expect(unchanged.summary.tracks.first.track.artwork, isNull);
  });
}