import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/utils/app_toast.dart';
import '../../core/utils/artist_resolver.dart';
import '../../data/models/song.dart';
import '../../providers/blacklist_provider.dart';
import '../../providers/kugou_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/menu_action_cell.dart';

/// 播放页右上角「更多」菜单里的内容黑名单入口：作为宫格单元放在「播放速度」
/// 后面，合并为单个「拉黑 / 管理拉黑」，点击后在弹层里选择歌曲或歌手。
///
/// 复用 [BlacklistProvider] 背后的内容黑名单：歌曲进「不感兴趣」桶，歌手进
/// 「已屏蔽歌手」桶。拉黑只影响推荐场景，不改变当前播放队列，也不自动切歌。
///
/// [hostContext] 必须是播放页自身的 context：点击后更多菜单会先关闭，后续的
/// 确认弹窗、歌手选择弹层和 Provider 读取不能依赖即将销毁的菜单子树 context。
class PlayerBlacklistSection extends StatefulWidget {
  const PlayerBlacklistSection({
    super.key,
    required this.song,
    required this.hostContext,
    required this.onCloseMenu,
  });

  final Song song;
  final BuildContext hostContext;
  final VoidCallback onCloseMenu;

  @override
  State<PlayerBlacklistSection> createState() => _PlayerBlacklistSectionState();
}

class _PlayerBlacklistSectionState extends State<PlayerBlacklistSection> {
  bool _acting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _prefetch());
  }

  /// 菜单打开时后台拉一次完整黑名单，让「取消拉黑 / 管理拉黑」状态尽快准确。
  /// Provider 会复用缓存与并发请求；这里失败不打扰用户，真正点击时会再校验。
  void _prefetch() {
    if (!mounted || !widget.hostContext.mounted) return;
    if (!_canBlacklistSong(widget.song)) return;
    final kugou = widget.hostContext.read<KugouProvider>();
    if (!kugou.isLoggedIn) return;
    final blacklist = widget.hostContext.read<BlacklistProvider>();
    if (!blacklist.isFullyLoaded('song')) {
      unawaited(_ensureReady(blacklist, 'song'));
    }
    final artists = _blacklistableArtistNames(widget.song);
    if (artists.isNotEmpty && !blacklist.isFullyLoaded('singer')) {
      unawaited(_ensureReady(blacklist, 'singer'));
    }
  }

  Future<void> _onBlacklistTap() async {
    if (_acting) return;
    final host = widget.hostContext;
    if (!host.mounted) return;
    final kugou = host.read<KugouProvider>();
    final blacklist = host.read<BlacklistProvider>();
    final artists = _blacklistableArtistNames(widget.song);
    setState(() => _acting = true);
    widget.onCloseMenu();
    try {
      if (!kugou.isLoggedIn) {
        showToast('请先登录后再拉黑', long: true);
        return;
      }
      final action = await showGlassM3EModalSheet<_BlacklistAction>(
        context: host,
        isScrollControlled: true,
        backgroundColor: Theme.of(host).colorScheme.surfaceContainerLow,
        builder: (_) => _BlacklistActionSheet(
          song: widget.song,
          artists: artists,
          blacklist: blacklist,
        ),
      );
      if (action == null || !host.mounted) return;
      switch (action) {
        case _BlacklistAction.song:
          await _toggleSong(host, blacklist, widget.song);
        case _BlacklistAction.singer:
          await _handleSingerAction(host, blacklist, artists);
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _handleSingerAction(
    BuildContext host,
    BlacklistProvider blacklist,
    List<String> artists,
  ) async {
    if (artists.isEmpty) return;
    _ArtistTarget? target;
    if (artists.length == 1) {
      target = await _resolveTargetForUi(widget.song, artists.first);
    } else {
      target = await showGlassM3EModalSheet<_ArtistTarget>(
        context: host,
        isScrollControlled: true,
        backgroundColor: Theme.of(host).colorScheme.surfaceContainerLow,
        builder: (_) => _SingerSelectorSheet(
          song: widget.song,
          names: artists,
          blacklist: blacklist,
        ),
      );
    }
    if (target == null || !host.mounted) return;
    await _toggleSinger(host, blacklist, target);
  }

  @override
  Widget build(BuildContext context) {
    final song = widget.song;
    // 本地、远程、云盘歌曲都不进入内容黑名单入口：云盘 hash 不是官方曲库
    // hash，歌手也无法从这类曲目可靠归属到官方歌手。
    if (!_canBlacklistSong(song)) return const SizedBox.shrink();
    final artists = _blacklistableArtistNames(song);

    final host = widget.hostContext;
    if (!host.mounted) return const SizedBox.shrink();
    final blacklist = host.read<BlacklistProvider>();

    return ListenableBuilder(
      listenable: blacklist,
      builder: (context, _) {
        final songHash = song.id.trim().toLowerCase();
        final songPresent =
            blacklist.statusFor('song', songHash) == BlacklistStatus.present;
        final singerActive = _hasBlockedSinger(song, artists, blacklist);
        final anyBlocked = songPresent || singerActive;
        // 直接作为宫格 Row 的单元占位，放在「播放速度」后面，不单独占一行。
        return MenuActionCell(
          icon: Icons.block,
          label: anyBlocked ? '管理拉黑' : '拉黑',
          active: anyBlocked,
          onTap: _onBlacklistTap,
        );
      },
    );
  }
}

enum _BlacklistAction { song, singer }

/// 合并入口后的第一层选择：歌曲 / 歌手，状态随黑名单缓存实时更新。
class _BlacklistActionSheet extends StatelessWidget {
  const _BlacklistActionSheet({
    required this.song,
    required this.artists,
    required this.blacklist,
  });

  final Song song;
  final List<String> artists;
  final BlacklistProvider blacklist;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        child: ListenableBuilder(
          listenable: blacklist,
          builder: (context, _) {
            final songHash = song.id.trim().toLowerCase();
            final songPresent =
                blacklist.statusFor('song', songHash) ==
                BlacklistStatus.present;
            final singerActive = _hasBlockedSinger(song, artists, blacklist);
            final singerLabel = artists.length > 1
                ? (singerActive ? '管理拉黑歌手' : '拉黑歌手')
                : (singerActive ? '取消拉黑歌手' : '拉黑歌手');
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    '选择操作',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                ListTile(
                  leading: Icon(
                    songPresent
                        ? Icons.thumb_up_off_alt
                        : Icons.thumb_down_off_alt,
                    color: songPresent ? colorScheme.primary : null,
                  ),
                  title: Text(songPresent ? '取消拉黑歌曲' : '拉黑歌曲'),
                  subtitle: Text(
                    song.displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(context, _BlacklistAction.song),
                ),
                if (artists.isNotEmpty)
                  ListTile(
                    leading: Icon(
                      Icons.person_off_outlined,
                      color: singerActive ? colorScheme.primary : null,
                    ),
                    title: Text(singerLabel),
                    subtitle: Text(
                      artists.join(' / '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () =>
                        Navigator.pop(context, _BlacklistAction.singer),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ArtistTarget {
  const _ArtistTarget({required this.id, required this.name});

  final String id;
  final String name;
}

/// 多歌手的逐人选择弹层：只把用户选中的那一位带回主流程，不默认取第一位。
class _SingerSelectorSheet extends StatefulWidget {
  const _SingerSelectorSheet({
    required this.song,
    required this.names,
    required this.blacklist,
  });

  final Song song;
  final List<String> names;
  final BlacklistProvider blacklist;

  @override
  State<_SingerSelectorSheet> createState() => _SingerSelectorSheetState();
}

class _SingerSelectorSheetState extends State<_SingerSelectorSheet> {
  String? _resolvingName;

  @override
  void initState() {
    super.initState();
    if (!widget.blacklist.isFullyLoaded('singer')) {
      unawaited(_ensureReady(widget.blacklist, 'singer'));
    }
  }

  Future<void> _select(String name) async {
    if (_resolvingName != null) return;
    setState(() => _resolvingName = name);
    final target = await _resolveTargetForUi(widget.song, name);
    if (!mounted) return;
    if (target == null) {
      setState(() => _resolvingName = null);
      return;
    }
    Navigator.pop(context, target);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '选择歌手',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            ListenableBuilder(
              listenable: widget.blacklist,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final name in widget.names)
                    _buildArtistTile(context, name, colorScheme),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildArtistTile(
    BuildContext context,
    String name,
    ColorScheme colorScheme,
  ) {
    final id = _knownArtistId(widget.song, name);
    final present =
        id != null &&
        widget.blacklist.statusFor('singer', id) == BlacklistStatus.present;
    final busy = _resolvingName != null;
    return ListTile(
      leading: const Icon(Icons.person_outline),
      title: Text(name),
      subtitle: present ? const Text('已拉黑，点击可取消') : null,
      trailing: _resolvingName == name
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              present ? Icons.block : Icons.chevron_right,
              color: present ? colorScheme.primary : null,
            ),
      enabled: !busy,
      onTap: busy ? null : () => _select(name),
    );
  }
}

bool _canBlacklistSong(Song song) =>
    song.isOnline &&
    song.supportsLibraryWrite &&
    song.id.trim().isNotEmpty;

List<String> _blacklistableArtistNames(Song song) {
  if (isUnknownArtist(song.artist)) return const [];
  final seen = <String>{};
  return [
    for (final name in splitSongArtistNames(song.artist))
      if (!isUnknownArtist(name) && seen.add(normalizeArtistName(name))) name,
  ];
}

String? _knownArtistId(Song song, String name) {
  final want = normalizeArtistName(name);
  for (final credit in song.artistCredits) {
    final id = credit.id.trim();
    if (id.isNotEmpty && normalizeArtistName(credit.name) == want) return id;
  }
  final artistId = song.artistId?.trim() ?? '';
  if (artistId.isNotEmpty &&
      _blacklistableArtistNames(song).length == 1 &&
      normalizeArtistName(song.artist) == want) {
    return artistId;
  }
  return null;
}

bool _hasBlockedSinger(
  Song song,
  List<String> names,
  BlacklistProvider blacklist,
) {
  for (final name in names) {
    final id = _knownArtistId(song, name);
    if (id != null &&
        blacklist.statusFor('singer', id) == BlacklistStatus.present) {
      return true;
    }
  }
  return false;
}

Future<bool> _ensureReady(BlacklistProvider blacklist, String label) async {
  if (!blacklist.isFullyLoaded(label)) {
    try {
      await blacklist.ensureFullyLoaded(label);
    } catch (_) {
      return false;
    }
  }
  return blacklist.isFullyLoaded(label);
}

KugouBlacklistEntry? _findEntry(
  BlacklistProvider blacklist,
  String label,
  String key,
) {
  for (final entry in blacklist.entries(label)) {
    if (entry.key == key) return entry;
  }
  return null;
}

Future<_ArtistTarget?> _resolveArtistTarget(Song song, String name) async {
  final known = _knownArtistId(song, name);
  if (known != null) return _ArtistTarget(id: known, name: name);
  final resolved = await resolveArtistForSong(song, name);
  if (resolved == null || resolved.id.trim().isEmpty) return null;
  final resolvedName = resolved.name.trim();
  return _ArtistTarget(
    id: resolved.id.trim(),
    name: resolvedName.isEmpty ? name : resolvedName,
  );
}

Future<_ArtistTarget?> _resolveTargetForUi(Song song, String name) async {
  try {
    final target = await _resolveArtistTarget(song, name);
    if (target == null) {
      showToast('未找到歌手「$name」', long: true);
    }
    return target;
  } catch (e) {
    showToast('搜索歌手失败：$e', long: true);
    return null;
  }
}

Future<void> _toggleSong(
  BuildContext hostContext,
  BlacklistProvider blacklist,
  Song song,
) async {
  final key = song.id.trim().toLowerCase();
  if (!await _ensureReady(blacklist, 'song')) {
    showToast('获取黑名单状态失败，请稍后重试', long: true);
    return;
  }
  if (!hostContext.mounted) return;

  final status = blacklist.statusFor('song', key);
  if (status == BlacklistStatus.present) {
    final entry = _findEntry(blacklist, 'song', key);
    if (entry == null) {
      showToast('未找到黑名单记录，请稍后重试', long: true);
      return;
    }
    final confirmed = await showGlassConfirmDialog(
      context: hostContext,
      title: '取消拉黑歌曲',
      content:
          '确定取消拉黑「${song.displayName}」吗？这首歌可能会再次出现在推荐中。',
      confirmText: '确认取消',
      destructive: true,
      filled: false,
    );
    if (confirmed != true || !hostContext.mounted) return;
    final ok = await blacklist.remove(entry);
    showToast(ok ? '已取消拉黑歌曲' : '操作失败，请稍后重试');
    return;
  }

  if (status != BlacklistStatus.absent) {
    showToast('获取黑名单状态失败，请稍后重试', long: true);
    return;
  }
  final confirmed = await showGlassConfirmDialog(
    context: hostContext,
    title: '拉黑歌曲',
    content:
        '拉黑「${song.displayName}」后，这首歌将不再出现在猜你喜欢、每日推荐等推荐场景中。可在账号管理 → 黑名单管理中恢复。',
    confirmText: '确认拉黑',
  );
  if (confirmed != true || !hostContext.mounted) return;
  final ok = await blacklist.addSong(
    hash: key,
    name: '${song.artist} - ${song.displayName}',
    mixSongId: song.albumAudioId,
  );
  showToast(ok ? '已拉黑歌曲' : '拉黑失败，请稍后重试');
}

Future<void> _toggleSinger(
  BuildContext hostContext,
  BlacklistProvider blacklist,
  _ArtistTarget target,
) async {
  if (!await _ensureReady(blacklist, 'singer')) {
    showToast('获取黑名单状态失败，请稍后重试', long: true);
    return;
  }
  if (!hostContext.mounted) return;

  final status = blacklist.statusFor('singer', target.id);
  if (status == BlacklistStatus.present) {
    final entry = _findEntry(blacklist, 'singer', target.id);
    if (entry == null) {
      showToast('未找到黑名单记录，请稍后重试', long: true);
      return;
    }
    final confirmed = await showGlassConfirmDialog(
      context: hostContext,
      title: '取消拉黑歌手',
      content: '确定取消拉黑歌手「${target.name}」吗？该歌手可能会再次出现在推荐中。',
      confirmText: '确认取消',
      destructive: true,
      filled: false,
    );
    if (confirmed != true || !hostContext.mounted) return;
    final ok = await blacklist.remove(entry);
    showToast(ok ? '已取消拉黑歌手「${target.name}」' : '操作失败，请稍后重试');
    return;
  }

  if (status != BlacklistStatus.absent) {
    showToast('获取黑名单状态失败，请稍后重试', long: true);
    return;
  }
  final confirmed = await showGlassConfirmDialog(
    context: hostContext,
    title: '拉黑歌手',
    content:
        '拉黑歌手「${target.name}」后，该歌手的作品将不再出现在猜你喜欢、每日推荐等推荐场景中。可在账号管理 → 黑名单管理中恢复。',
    confirmText: '确认拉黑',
  );
  if (confirmed != true || !hostContext.mounted) return;
  final ok = await blacklist.addSinger(singerId: target.id, name: target.name);
  showToast(ok ? '已拉黑歌手「${target.name}」' : '拉黑失败，请稍后重试');
}