import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../core/utils/app_haptics.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../core/utils/local_lyric_loader.dart';
import '../../core/utils/lyric_identity.dart';
import '../../data/models/song.dart';
import '../../data/repositories/lyric_selection_repository.dart';
import '../../data/repositories/song_match_repository.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/song_match_provider.dart';
import '../../services/kugou_api/lyric_candidate.dart';
import '../../widgets/apple_lyrics/models/lyric_line.dart';
import '../../widgets/apple_lyrics/parsers/lyric_parser_chain.dart';
import '../../widgets/glass/glass_sheet.dart';

/// 歌词源面板：手动为某首歌挑一个歌词版本。
///
/// 与原自动择优的关系：
/// - **智能推荐**：酷狗 `man=no` 的官方默认命中，与不选版本时播放的完全一致；
/// - **手动选择**：按候选 id/accesskey 记忆到本地，下次播放这首歌唱直接生效；
/// - **恢复智能推荐**：清掉记忆，回到自动择优。
///
/// 面板只负责「选 + 预览 + 落库」，取词由各消费点收到广播后各自重取
/// （见 `LyricSelectionController`），因此不会出现「面板切了、歌词没变」。
Future<void> showLyricSourceSheet(BuildContext context, Song song) async {
  await showGlassM3EModalSheet(
    context: context,
    // 与歌曲更多菜单同口径：实色背景，避免透出封面/壁纸难辨认
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
    builder: (_) => _LyricSourceSheet(song: song),
  );
}

/// 面板列表里的一项：在线候选，或本地歌曲的内嵌歌词。
class _SourceCandidate {
  final LyricCandidate? online;
  final String? embeddedContent;

  const _SourceCandidate.online(LyricCandidate candidate)
    : online = candidate,
      embeddedContent = null;

  const _SourceCandidate.embedded(String content)
    : online = null,
      embeddedContent = content;

  bool get isEmbedded => online == null;

  /// 与 [LyricCandidate.key] 同构；内嵌用固定键，便于选中态复用一套逻辑。
  String get key => online?.key ?? 'embedded';

  String? get song => online?.song;

  String? get singer => online?.singer;

  int get score => online?.score ?? 0;

  int get durationMs => online?.durationMs ?? 0;

  int? get contenttype => online?.contenttype;

  int? get krctype => online?.krctype;

  String? get language => online?.language;

  String get sourceLabel => isEmbedded ? '内嵌歌词' : online!.sourceLabel;
}

class _LyricSourceSheet extends StatefulWidget {
  final Song song;

  const _LyricSourceSheet({required this.song});

  @override
  State<_LyricSourceSheet> createState() => _LyricSourceSheetState();
}

class _LyricSourceSheetState extends State<_LyricSourceSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _artistCtrl;

  /// 歌词身份。initState 里先按「无匹配记忆」口径同步算一份（早于任何 await，
/// 用户点搜索时必定已有值），bootstrap 拿到匹配记忆后再覆盖成真实身份。
  late LyricIdentity _identity;

  List<_SourceCandidate> _candidates = const [];
  String _autoKey = '';
  String _selectedKey = '';
  bool _isLoading = false;
  bool _isApplying = false;
  String? _error;

  /// 面板打开时这首歌实际在用的版本（用于标「当前」）。
  String? _currentKey;

  /// 打开时是否已有手动选择（决定是否显示「恢复智能推荐」）。
  bool _hasManualSelection = false;

  /// 已记住的手动选择版本键（重开/重搜时优先选中它）。
  String _manualKey = '';

  /// 内嵌歌词（仅本地歌曲、且能读到）。
  String? _embeddedContent;

  // 请求代次：切歌/关闭/重搜时作废旧响应，避免迟到结果覆盖新状态。
  int _loadSerial = 0;
  int _previewSerial = 0;

  List<LyricLine> _previewLines = const [];
  bool _previewLoading = false;
  bool _previewHasTranslation = false;
  bool _previewHasRoma = false;
  bool _previewScrollable = false;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.song.displayName);
    _artistCtrl = TextEditingController(
      text: isUnknownArtist(widget.song.artist) ? '' : widget.song.artist,
    );
    // 先给一份同步身份（无匹配记忆口径），bootstrap 里再用真实 match 覆盖
    _identity = resolveLyricIdentity(widget.song);
    _titleCtrl.addListener(_onQueryEdited);
    _artistCtrl.addListener(_onQueryEdited);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _loadSerial++;
    _previewSerial++;
    _titleCtrl.removeListener(_onQueryEdited);
    _artistCtrl.removeListener(_onQueryEdited);
    _titleCtrl.dispose();
    _artistCtrl.dispose();
    super.dispose();
  }

  void _onQueryEdited() {
    if (mounted) setState(() {});
  }

  /// 播放器（面板可能在没有 PlayerProvider 的宿主里被打开，读不到就当未播放）。
  PlayerProvider? get _player {
    try {
      return context.read<PlayerProvider>();
    } catch (_) {
      return null;
    }
  }

  /// 首次进入：解析身份、读手动选择与内嵌歌词、拉候选列表。
  Future<void> _bootstrap() async {
    await SongMatchRepository().ensureLoaded();
    final repository = LyricSelectionRepository();
    await repository.ensureLoaded();
    if (!mounted) return;

    final match = matchInfoForSong(widget.song);
    _identity = resolveLyricIdentity(widget.song, match: match);
    final remembered = repository.get(_identity.key);
    _hasManualSelection = remembered != null;
    _manualKey = remembered?.key ?? '';

    // 内嵌歌词只有本地歌曲可读；云盘/在线歌曲没有本地文件。
    if (!widget.song.isOnline && !widget.song.isCloud) {
      try {
        _embeddedContent = await LocalLyricLoader.loadForSongAsync(
          localPath: widget.song.localPath,
          cachedLyrics: widget.song.localLyrics,
        );
      } catch (_) {
        // 读不到内嵌歌词不影响在线候选
      }
    }
    if (!mounted) return;

    final player = _player;
    final kugou = context.read<KugouProvider>();
    _currentKey = player?.currentSong?.id == widget.song.id
        ? kugou.currentLyricCandidateKey
        : null;

    await _loadCandidates();
  }

  /// 当前有效查询：优先用面板里输入的歌名/歌手（用户可能改过）。
  String get _queryTitle => _titleCtrl.text.trim();

  String get _queryArtist => _artistCtrl.text.trim();

  bool get _hasQuery => _queryTitle.isNotEmpty || _queryArtist.isNotEmpty;

  /// 列表查询条件：身份 hash 优先；被用户改过检索词时退化为关键词。
  ({String? hash, String? keywords}) get _listQuery {
    final identityArtist = isUnknownArtist(widget.song.artist)
        ? ''
        : widget.song.artist.trim();
    final edited =
        _queryTitle != widget.song.displayName.trim() ||
        _queryArtist != identityArtist;
    if (edited) {
      return (hash: null, keywords: '$_queryTitle $_queryArtist'.trim());
    }
    return (
      hash: _identity.hash.isEmpty ? null : _identity.hash,
      keywords: _identity.searchName,
    );
  }

  Future<void> _loadCandidates({bool force = false}) async {
    if (_identity.isEmpty) {
      setState(() {
        _isLoading = false;
        _candidates = const [];
        _error = '这首歌没有可用于检索歌词的信息';
      });
      return;
    }
    final serial = ++_loadSerial;
    final query = _listQuery;
    final kugou = context.read<KugouProvider>();
    setState(() {
      _isLoading = true;
      _error = null;
      _autoKey = '';
      _previewLines = const [];
      _selectedKey = '';
    });

    try {
      // man=yes 拿完整列表；man=no 拿官方默认命中，用于标「智能推荐」并排首位。
      // 两个请求一起 wait：任一失败都走统一的错误态，也不会留下没人 await 的
      // 未处理异常（手写两个 Future 时漏 await 的那个会冒到 Zone）。
      final results = await Future.wait<List<LyricCandidate>>([
        kugou.searchLyricCandidatesFor(
          _identity.key,
          hash: query.hash,
          keywords: query.keywords,
          durationMs: _identity.durationMs,
          albumAudioId: _identity.albumAudioId,
          man: true,
          force: force,
        ),
        kugou.searchLyricCandidatesFor(
          _identity.key,
          hash: query.hash,
          keywords: query.keywords,
          durationMs: _identity.durationMs,
          albumAudioId: _identity.albumAudioId,
          man: false,
          force: force,
        ),
      ]);
      final list = results[0];
      final autoList = results[1];
      if (!mounted || serial != _loadSerial) return;

      final auto = autoList.isNotEmpty ? autoList.first : null;
      // accesskey 跨请求可能变化：按 id 把「官方默认」定位到列表里那一项，
      // 定位不到时把它本身插到首位（保证「智能推荐」始终可见）。
      final matched = auto == null
          ? null
          : list.where((c) => c.id == auto.id).firstOrNull;
      final ordered = <_SourceCandidate>[];
      if (auto != null) {
        ordered.add(_SourceCandidate.online(matched ?? auto));
      }
      for (final candidate in list) {
        if (auto != null && candidate.id == auto.id) continue;
        ordered.add(_SourceCandidate.online(candidate));
      }

      setState(() {
        _isLoading = false;
        _error = null;
        _autoKey = (matched ?? auto)?.key ?? '';
        _candidates = [
          if (_embeddedContent != null)
            _SourceCandidate.embedded(_embeddedContent!),
          ...ordered,
        ];
        _selectedKey = _pickInitialKey();
      });
      unawaited(_loadPreview());
    } catch (_) {
      if (!mounted || serial != _loadSerial) return;
      setState(() {
        _isLoading = false;
        _error = '歌词搜索失败，请重试';
        _candidates = [
          if (_embeddedContent != null)
            _SourceCandidate.embedded(_embeddedContent!),
        ];
        _selectedKey = _candidates.isEmpty ? '' : _candidates.first.key;
      });
      unawaited(_loadPreview());
    }
  }

  /// 初始选中优先级：本次点击 → 已记住的手动选择 → 当前在用版本 → 智能推荐
  /// → 首个在线版 → 内嵌。
  String _pickInitialKey() {
    final keys = _candidates.map((c) => c.key).toSet();
    for (final key in <String?>[
      _selectedKey,
      _manualKey,
      _currentKey,
      _autoKey,
    ]) {
      if (key == null || key.isEmpty) continue;
      if (keys.contains(key)) return key;
      // accesskey 变了但 id 相同：仍视为同一版本（版本身份看 id）。
      final id = key.split(':').first;
      final sameId = _candidates.where(
        (c) => !c.isEmbedded && c.online?.id == id,
      );
      if (sameId.isNotEmpty) return sameId.first.key;
    }
    final firstOnline = _candidates.where((c) => !c.isEmbedded);
    if (firstOnline.isNotEmpty) return firstOnline.first.key;
    return _candidates.isEmpty ? '' : _candidates.first.key;
  }

  _SourceCandidate? get _selected {
    for (final candidate in _candidates) {
      if (candidate.key == _selectedKey) return candidate;
    }
    return null;
  }

  void _select(_SourceCandidate candidate) {
    AppHaptics.lightImpact(HapticCategory.control);
    if (candidate.key == _selectedKey) return;
    setState(() => _selectedKey = candidate.key);
    unawaited(_loadPreview());
  }

  /// 拉取选中候选的正文做预览（不写 provider 状态，不影响正在播放的歌词）。
  Future<void> _loadPreview() async {
    final candidate = _selected;
    final serial = ++_previewSerial;
    setState(() {
      _previewLines = const [];
      _previewHasTranslation = false;
      _previewHasRoma = false;
      _previewScrollable = false;
      _previewLoading = candidate != null;
    });
    if (candidate == null) return;

    try {
      String text = '';
      String? translation;
      String? roma;
      if (candidate.isEmbedded) {
        text = candidate.embeddedContent ?? '';
      } else {
        final lyric = await context.read<KugouProvider>().previewLyricCandidate(
          candidate.online!,
        );
        text =
            lyric?.displayKrcLyric ??
            lyric?.displayLrcLyric ??
            lyric?.displayLyric ??
            '';
        translation = lyric?.translatedContent;
        roma = lyric?.romaContent;
      }
      if (!mounted || serial != _previewSerial) return;
      final lines = text.trim().isEmpty
          ? const <LyricLine>[]
          : LyricParserChain.parse(
              text,
              translationText: translation,
              romaText: roma,
            );
      setState(() {
        _previewLoading = false;
        _previewLines = lines;
        _previewHasTranslation = lines.any(
          (l) => (l.translation ?? '').trim().isNotEmpty,
        );
        _previewHasRoma = lines.any(
          (l) =>
              (l.roma ?? '').trim().isNotEmpty || l.hasWordPronunciation,
        );
        _previewScrollable = lines.isNotEmpty;
      });
    } catch (_) {
      if (!mounted || serial != _previewSerial) return;
      setState(() => _previewLoading = false);
    }
  }

  Future<void> _apply() async {
    final candidate = _selected;
    if (candidate == null || _isApplying) return;
    AppHaptics.lightImpact(HapticCategory.control);
    setState(() => _isApplying = true);
    final kugou = context.read<KugouProvider>();
    try {
      if (candidate.isEmbedded) {
        // 内嵌与在线是两级偏好：清掉在线手动位，再把这首歌改回「内嵌优先」。
        await kugou.restoreAutoLyric(_identity.key);
        await _setPreferOnlineLyrics(false);
      } else {
        await kugou.applyLyricCandidate(_identity.key, candidate.online!);
        // 本地/云盘歌曲默认内嵌优先，选在线版本必须同时抬到在线优先。
        if (!widget.song.isOnline || widget.song.isCloud) {
          await _setPreferOnlineLyrics(true);
        }
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    showToast('歌词版本已应用');
  }

  Future<void> _restoreAuto() async {
    if (_isApplying) return;
    AppHaptics.lightImpact(HapticCategory.control);
    setState(() => _isApplying = true);
    try {
      await context.read<KugouProvider>().restoreAutoLyric(_identity.key);
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    showToast('已改为智能推荐');
  }

  /// 单曲「使用在线歌词」偏好（仅本地/云盘歌曲有意义，未匹配时内部是 no-op）。
  Future<void> _setPreferOnlineLyrics(bool value) async {
    try {
      await context.read<SongMatchProvider>().setUseOnlineLyrics(
        widget.song,
        value,
      );
    } catch (_) {
      // 没有匹配记忆或 Provider 缺席：在线版本本身已记账，不影响播放
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        // 键盘弹出时抬升内容，避免输入框被遮挡
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(colorScheme),
              Divider(height: 1, color: colorScheme.outlineVariant),
              _buildSearchBar(colorScheme),
              _buildStatusRow(colorScheme),
              Divider(height: 1, color: colorScheme.outlineVariant),
              Flexible(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 720;
                    final listPane = _buildCandidatePane(colorScheme);
                    final previewPane = _buildPreviewPane(colorScheme);
                    if (wide) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 9, child: listPane),
                          VerticalDivider(
                            width: 1,
                            color: colorScheme.outlineVariant,
                          ),
                          Expanded(flex: 11, child: previewPane),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        Expanded(flex: 6, child: listPane),
                        Divider(height: 1, color: colorScheme.outlineVariant),
                        Expanded(flex: 5, child: previewPane),
                      ],
                    );
                  },
                ),
              ),
              Divider(height: 1, color: colorScheme.outlineVariant),
              _buildFooter(colorScheme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('选择歌词', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 2),
                Text(
                  '${widget.song.displayName} · ${widget.song.artist}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: '关闭',
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _titleCtrl,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              // 守卫测试要求所有 TextField 接统一长按菜单
              contextMenuBuilder: buildAppTextContextMenu,
              decoration: const InputDecoration(
                labelText: '歌名',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _artistCtrl,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              contextMenuBuilder: buildAppTextContextMenu,
              decoration: const InputDecoration(
                labelText: '歌手',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          IconButton(
            icon: Icon(Icons.search, color: colorScheme.primary),
            tooltip: '按输入的歌名歌手搜索',
            onPressed: _hasQuery && !_isLoading ? _search : null,
          ),
        ],
      ),
    );
  }

  Future<void> _search() async {
    if (!_hasQuery) return;
    await _loadCandidates();
  }

  Widget _buildStatusRow(ColorScheme colorScheme) {
    final current = _currentCandidateLabel();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              current,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_hasManualSelection)
            TextButton(
              onPressed: _isApplying ? null : _restoreAuto,
              child: const Text('恢复智能推荐'),
            ),
        ],
      ),
    );
  }

  String _currentCandidateLabel() {
    if (_hasManualSelection) return '当前：手动选择的版本';
    for (final candidate in _candidates) {
      if (_currentKey != null && candidate.key == _currentKey) {
        return '当前：${candidate.sourceLabel}';
      }
    }
    return '当前：智能推荐（官方默认版本）';
  }

  Widget _buildCandidatePane(ColorScheme colorScheme) {
    if (_isLoading && _candidates.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: M3ELoadingIndicator()),
      );
    }
    if (_candidates.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error ?? '没有找到匹配的歌词',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _isLoading ? null : () => _loadCandidates(force: true),
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    return TvScrollRegion(
      memoryKey: 'lyric-source-candidates',
      child: ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        itemCount: _candidates.length + (_error == null ? 0 : 1),
        itemBuilder: (context, index) {
          if (index == _candidates.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                _error!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            );
          }
          return _buildCandidateRow(colorScheme, _candidates[index]);
        },
      ),
    );
  }

  /// 推荐星级：score 0~100 → 0~5 星，按 0.5 粒度（与 EchoMusic 同口径）。
  double _stars(_SourceCandidate candidate) {
    final score = candidate.score;
    if (score <= 0) return 0;
    final stars = (score / 20 * 2).round() / 2;
    return stars.clamp(0, 5).toDouble();
  }

  /// 候选标签：来源 / 翻译 / 音译 / 逐字 / 无法滚动 / 语言。
  List<({String text, IconData? icon})> _candidateTags(_SourceCandidate c) {
    final tags = <({String text, IconData? icon})>[];
    if (c.isEmbedded) {
      tags.add((text: '内嵌歌词', icon: Icons.album_outlined));
      tags.add((text: _previewScrollable ? '带时间轴' : '纯文本', icon: null));
      return tags;
    }
    if (c.key == _autoKey) {
      tags.add((text: '智能推荐', icon: Icons.auto_awesome));
    }
    tags.add((text: c.sourceLabel, icon: null));
    if (c.key == _selectedKey) {
      // 选中项的预览是实时解析的，能判定翻译/音译能力
      if (_previewHasTranslation) tags.add((text: '翻译', icon: null));
      if (_previewHasRoma) tags.add((text: '音译', icon: null));
      if (c.krctype == 1) tags.add((text: '逐字', icon: null));
      if (c.contenttype == 2) tags.add((text: '无法滚动', icon: null));
    } else {
      if (c.krctype == 1) tags.add((text: '逐字', icon: null));
      if (c.contenttype == 2) tags.add((text: '无法滚动', icon: null));
    }
    final language = c.language?.trim() ?? '';
    if (language.isNotEmpty) tags.add((text: language, icon: null));
    return tags;
  }

  /// 时长差（秒）：与当前歌曲时长比较，偏差大时提示可能不同步。
  int? _durationDiffSeconds(_SourceCandidate candidate) {
    final candidateMs = candidate.durationMs;
    final songMs = widget.song.duration.inMilliseconds;
    if (candidateMs <= 0 || songMs <= 0) return null;
    return ((candidateMs - songMs) / 1000).round();
  }

  bool _hasLargeDurationDiff(_SourceCandidate candidate) {
    final diff = _durationDiffSeconds(candidate);
    return diff != null && diff.abs() > 5;
  }

  Widget _buildCandidateRow(ColorScheme colorScheme, _SourceCandidate candidate) {
    final selected = candidate.key == _selectedKey;
    final isCurrent = _currentKey != null && candidate.key == _currentKey;
    final title = candidate.song?.trim().isNotEmpty == true
        ? candidate.song!
        : widget.song.displayName;
    final singer = candidate.singer?.trim().isNotEmpty == true
        ? candidate.singer!
        : (isUnknownArtist(widget.song.artist) ? '' : widget.song.artist);
    final stars = _stars(candidate);
    final tags = _candidateTags(candidate);
    final durationDiff = _durationDiffSeconds(candidate);
    final largeDiff = _hasLargeDurationDiff(candidate);

    final semantics = StringBuffer(title);
    if (singer.isNotEmpty) semantics.write(' - $singer');
    semantics.write('，${candidate.sourceLabel}');
    if (!candidate.isEmbedded && stars > 0) {
      semantics.write('，推荐 ${stars.toStringAsFixed(1)} 星');
    }
    for (final tag in tags) {
      if (tag.text == candidate.sourceLabel) continue;
      semantics.write('，${tag.text}');
    }
    if (durationDiff != null && durationDiff != 0) {
      semantics.write('，时长${durationDiff > 0 ? '多' : '少'} ${durationDiff.abs()} 秒');
    }
    if (isCurrent) semantics.write('，当前使用');

    Widget row = Semantics(
      container: true,
      button: true,
      selected: selected,
      label: semantics.toString(),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _select(candidate),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: selected
                ? colorScheme.primary.withValues(alpha: 0.10)
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
            border: Border.all(
              color: selected
                  ? colorScheme.primary.withValues(alpha: 0.45)
                  : colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            singer.isEmpty ? title : '$title - $singer',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final tag in tags) _buildTag(colorScheme, tag),
                        if (durationDiff != null && durationDiff != 0)
                          _buildTag(
                            colorScheme,
                            (
                              text: '${durationDiff > 0 ? '+' : ''}$durationDiff s',
                              icon: null,
                            ),
                            warn: largeDiff,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (!candidate.isEmbedded && stars > 0)
                ExcludeSemantics(child: _buildStars(colorScheme, stars)),
              const SizedBox(width: 6),
              Icon(
                selected
                    ? Icons.check_circle
                    : Icons.radio_button_unchecked,
                size: 20,
                color: selected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
      ),
    );

    // tv: 单停点接遥控焦点线（OK = 选中该版本）
    if (kTvBuild) {
      row = DpadFocusable(
        onSelect: () => _select(candidate),
        child: row,
      );
    }
    return row;
  }

  Widget _buildTag(
    ColorScheme colorScheme,
    ({String text, IconData? icon}) tag, {
    bool warn = false,
  }) {
    final color = warn ? colorScheme.error : colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: warn
            ? colorScheme.error.withValues(alpha: 0.12)
            : colorScheme.surface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tag.icon != null) ...[
            Icon(tag.icon, size: 12, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            tag.text,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildStars(ColorScheme colorScheme, double rating) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            rating >= i
                ? Icons.star_rounded
                : (rating >= i - 0.5
                      ? Icons.star_half_rounded
                      : Icons.star_outline_rounded),
            size: 14,
            color: rating >= i - 0.5
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
      ],
    );
  }

  Widget _buildPreviewPane(ColorScheme colorScheme) {
    final candidate = _selected;
    final lineCount = _previewLines.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('歌词预览', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(width: 8),
              if (lineCount > 0)
                Text(
                  '$lineCount 行',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              const Spacer(),
              if (_previewHasTranslation)
                _buildTag(colorScheme, (text: '翻译', icon: null)),
              if (_previewHasTranslation) const SizedBox(width: 4),
              if (_previewHasRoma)
                _buildTag(colorScheme, (text: '音译', icon: null)),
            ],
          ),
          if (candidate != null && _hasLargeDurationDiff(candidate))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, size: 14, color: colorScheme.error),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '这份歌词时长差异较大，可能不同步',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
                color: colorScheme.surfaceContainerLowest.withValues(
                  alpha: 0.4,
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: _buildPreviewBody(colorScheme, candidate),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewBody(
    ColorScheme colorScheme,
    _SourceCandidate? candidate,
  ) {
    if (candidate == null) {
      return Center(
        child: Text(
          '选择左侧任一版本查看预览',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      );
    }
    if (_previewLoading) {
      return Center(
        child: Text(
          '正在加载预览…',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      );
    }
    if (_previewLines.isEmpty) {
      return Center(
        child: Text(
          '这份歌词没有可预览的时间轴内容',
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      );
    }

    // 正在播放这首歌时按播放位置高亮当前行（订阅 200ms 的位置通知，
    // 只重建这 11 行；不是当前歌曲就固定显示开头，避免无意义刷新）。
    final player = _player;
    if (player == null || player.currentSong?.id != widget.song.id) {
      return _buildPreviewLines(colorScheme, _previewLines, -1, 0);
    }
    return ValueListenableBuilder<Duration>(
      valueListenable: player.positionNotifier,
      builder: (context, position, _) {
        final index = _activeLineIndex(position.inMilliseconds);
        final start = index < 0 ? 0 : (index - 5).clamp(0, _previewLines.length);
        return _buildPreviewLines(colorScheme, _previewLines, index, start);
      },
    );
  }

  int _activeLineIndex(int positionMs) {
    var index = -1;
    for (var i = 0; i < _previewLines.length; i++) {
      if (positionMs >= _previewLines[i].startTime) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  Widget _buildPreviewLines(
    ColorScheme colorScheme,
    List<LyricLine> lines,
    int activeIndex,
    int start,
  ) {
    final end = (start + 11).clamp(0, lines.length);
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: end - start,
      itemBuilder: (context, offset) {
        final index = start + offset;
        final line = lines[index];
        final active = index == activeIndex;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                line.text,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: active
                      ? colorScheme.onSurface
                      : colorScheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              if ((line.translation ?? '').trim().isNotEmpty)
                Text(
                  line.translation!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.9),
                  ),
                ),
              if ((line.roma ?? '').trim().isNotEmpty)
                Text(
                  line.roma!,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFooter(ColorScheme colorScheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: _isLoading || _isApplying
                ? null
                : () => _loadCandidates(force: true),
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('重新匹配'),
          ),
          const Spacer(),
          TextButton(
            onPressed: _isApplying ? null : () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _isApplying || _selected == null ? null : _apply,
            child: _isApplying
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('应用'),
          ),
        ],
      ),
    );
  }
}