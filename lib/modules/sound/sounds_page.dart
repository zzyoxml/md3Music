import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart' hide M3EPullToRefreshIndicator;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/remote/tv_scroll_region.dart';
import '../../core/services/equalizer_service.dart';
import '../../core/services/viper_master_service.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';

/// 社区音效条目（/get/model → ocean/v6/sound/list 的 data[] 元素）。
///
/// classify=2 为官方蝰蛇音效，classify=3 为社区音效。
/// 会员专属音效不下发 .irs（[soundUrl] 为空、仅有 vpf 专有格式），
/// 本页统一过滤，只保留可应用的免费条目。
class KugouSoundItem {
  final int id;
  final String name;
  final int classify;
  final String tagName;
  final String author;
  final String? authorHeader;
  final String intro;
  final List<String> labels;
  final String? iconUrl;
  final String? soundUrl;
  final int userCount;
  final int vpfSize;
  final String sourceLabel;
  final bool isFree;

  const KugouSoundItem({
    required this.id,
    required this.name,
    required this.classify,
    required this.tagName,
    this.author = '',
    this.authorHeader,
    this.intro = '',
    this.labels = const [],
    this.iconUrl,
    this.soundUrl,
    this.userCount = 0,
    this.vpfSize = 0,
    this.sourceLabel = '社区',
    this.isFree = true,
  });

  bool get isOfficial => classify == 2;

  /// 是否带音效文件（会员专属音效不下发此字段）。
  bool get available => soundUrl != null && soundUrl!.isNotEmpty;

  static KugouSoundItem? fromJson(
    dynamic json, {
    String source = '社区',
    String? fallbackTag,
  }) {
    if (json is! Map) return null;
    String str(String key) {
      final v = json[key];
      return v == null ? '' : v.toString();
    }

    final nested = json['sound'];
    final soundMap = nested is Map ? nested : null;
    String value(String key) {
      final rawTop = json[key];
      final top = rawTop is Map || rawTop is List ? '' : str(key);
      if (top.isNotEmpty) return top;
      final inner = soundMap?[key];
      return inner == null ? '' : inner.toString();
    }

    final labels = <String>[];
    final rawLabels = json['label'];
    if (rawLabels is List) {
      for (final l in rawLabels) {
        if (l != null && l.toString().isNotEmpty) labels.add(l.toString());
      }
    }
    final id =
        int.tryParse(value('id')) ??
        int.tryParse(str('model_id')) ??
        int.tryParse(str('brand_id')) ??
        0;
    final name = value('name').isNotEmpty ? value('name') : str('model');
    final soundUrl = value('sound');
    final privilege = int.tryParse(value('privilege'));
    final unlocked = int.tryParse(str('is_unlocked'));
    final free =
        (privilege == null || privilege == 0) &&
        (unlocked == null || unlocked != 0) &&
        soundUrl.isNotEmpty;
    final icon = value('icon_url').isNotEmpty
        ? value('icon_url')
        : (str('model_icon').isNotEmpty ? str('model_icon') : str('logo'));
    return KugouSoundItem(
      id: id,
      name: name,
      classify: int.tryParse(str('classify')) ?? (source == '明星' ? 1 : 3),
      tagName: str('tag_name').isNotEmpty
          ? str('tag_name')
          : (fallbackTag ?? source),
      author: str('author').isNotEmpty ? str('author') : str('brand_name'),
      authorHeader: str('author_header').isEmpty ? null : str('author_header'),
      intro: str('intro').isNotEmpty ? str('intro') : str('model'),
      labels: labels,
      iconUrl: icon.isEmpty ? null : icon,
      soundUrl: soundUrl.isEmpty ? null : soundUrl,
      userCount: int.tryParse(str('user_count')) ?? 0,
      vpfSize: int.tryParse(str('vpfsize')) ?? 0,
      sourceLabel: source,
      isFree: free,
    );
  }
}

enum _SoundCatalog { community, artist, earphone }

class _EffectBrand {
  final int id;
  final String name;
  final String? logo;

  const _EffectBrand({required this.id, required this.name, this.logo});
}

/// 使用人数格式化：95439187 → "9543.9万"，120000000 → "1.2亿"。
String _formatUserCount(int n) {
  if (n >= 100000000) {
    return '${(n / 100000000).toStringAsFixed(1)}亿';
  }
  if (n >= 10000) {
    return '${(n / 10000).toStringAsFixed(1)}万';
  }
  return '$n';
}

/// 分类固定展示顺序。
const List<String> _kTagOrder = ['重低音', '设备模拟', '环绕', '人声', '趣味', '其他'];

class SoundsPage extends StatefulWidget {
  const SoundsPage({super.key});

  @override
  State<SoundsPage> createState() => _SoundsPageState();
}

class _SoundsPageState extends State<SoundsPage> {
  final KugouApiClient _api = KugouApiClient();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchController = TextEditingController();

  int _sort = 3; // 固定最热排序
  int? _classify; // null=全部 2=蝰蛇官方 3=社区
  String? _tag; // null=全部分类
  _SoundCatalog _catalog = _SoundCatalog.community;
  List<_EffectBrand> _brands = [];
  int? _selectedBrandId;

  List<KugouSoundItem> _items = [];
  int _page = 1;
  bool _hasMore = true;
  bool _loading = false;
  bool _loadingMore = false;

  // 搜索（上游无搜索参数，客户端多页匹配热门/最新榜单）
  bool _searchMode = false;
  bool _searching = false;
  String _searchKeyword = '';
  List<KugouSoundItem> _searchResults = [];

  int? _appliedId;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadLocalState();
    _refresh();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// 恢复已应用音效标记（均衡器侧的预设/开关由 EqualizerService 自行持久化，
  /// 杀后台重启后播放时自动重新生效）。
  Future<void> _loadLocalState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final appliedId = prefs.getInt('sound_applied_id');
      if (!mounted) return;
      setState(() => _appliedId = appliedId);
    } catch (e) {
      debugPrint('[Sounds] loadLocalState error: $e');
    }
  }

  void _onScroll() {
    if (_searchMode || !_hasMore || _loadingMore || _loading) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  List<KugouSoundItem> _parseItems(Map<String, dynamic>? resp) {
    if (resp == null || resp['status'] != 1) return [];
    final data = resp['data'];
    if (data is! List) return [];
    return _parseList(data);
  }

  List<KugouSoundItem> _parseList(List<dynamic> data, {String? source}) {
    final out = <KugouSoundItem>[];
    for (final e in data) {
      final item = KugouSoundItem.fromJson(e, source: source ?? _catalogLabel);
      // 过滤会员专属、仅 VPF 配置以及无效条目。
      if (item != null && item.id > 0 && item.available && item.isFree) {
        out.add(item);
      }
    }
    return out;
  }

  String get _catalogLabel {
    switch (_catalog) {
      case _SoundCatalog.community:
        return '社区';
      case _SoundCatalog.artist:
        return '明星';
      case _SoundCatalog.earphone:
        return '耳机';
    }
  }

  List<_EffectBrand> _parseBrands(Map<String, dynamic>? resp) {
    final data = resp?['data'];
    final values = <dynamic>[];
    if (data is Map) {
      final hot = data['hot_list'];
      if (hot is List) values.addAll(hot);
      for (final entry in data.entries) {
        if (entry.key != 'hot_list' && entry.value is List) {
          values.addAll(entry.value as List);
        }
      }
    } else if (data is List) {
      values.addAll(data);
    }
    final seen = <int>{};
    final result = <_EffectBrand>[];
    for (final raw in values) {
      if (raw is! Map) continue;
      final id = int.tryParse('${raw['brand_id'] ?? raw['id'] ?? ''}') ?? 0;
      final name = '${raw['brand'] ?? raw['brand_name'] ?? raw['name'] ?? ''}';
      if (id > 0 && name.isNotEmpty && seen.add(id)) {
        result.add(
          _EffectBrand(
            id: id,
            name: name,
            logo: '${raw['logo'] ?? ''}'.trim().isEmpty
                ? null
                : '${raw['logo']}',
          ),
        );
      }
    }
    return result;
  }

  List<KugouSoundItem> _parseNestedBrandItems(
    Map<String, dynamic>? resp, {
    required String source,
  }) {
    final data = resp?['data'];
    if (data is! Map || data['list'] is! List) return [];
    return _parseList(data['list'] as List<dynamic>, source: source);
  }

  List<KugouSoundItem> _parseMatchedItems(Map<String, dynamic>? resp) {
    final common = resp?['data'];
    if (common is! Map) return [];
    final out = <KugouSoundItem>[];
    for (final key in ['common', 'earphone', 'brand']) {
      final item = common[key];
      final parsed = KugouSoundItem.fromJson(item, source: '耳机');
      if (parsed != null &&
          parsed.id > 0 &&
          parsed.available &&
          parsed.isFree) {
        out.add(parsed);
      }
    }
    return out;
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _page = 1;
      _hasMore = true;
      _selectedBrandId = null;
    });
    List<KugouSoundItem> list = [];
    List<_EffectBrand> brands = [];
    bool hasMore = true;
    if (_catalog == _SoundCatalog.community) {
      list = _parseItems(
        await _api.getSoundModel(sort: _sort, page: 1, pagesize: 30),
      );
    } else if (_catalog == _SoundCatalog.artist) {
      list = _parseItems(await _api.getArtistEffects(page: 1, pagesize: 30));
    } else if (_catalog == _SoundCatalog.earphone) {
      final responses = await Future.wait([
        _api.getEffectBrands(pagesize: 100),
        _api.getEffectMatch(),
      ]);
      brands = _parseBrands(responses[0]);
      list = await _loadAllEarphoneItems(brands, responses[1]);
      hasMore = false;
    }
    if (!mounted) return;
    setState(() {
      _items = list;
      _brands = brands;
      _loading = false;
      _hasMore = hasMore && list.length >= 30;
    });
  }

  /// “全部”耳机分类：汇总所有品牌下发的免费音效，并按音效 ID 去重。
  Future<List<KugouSoundItem>> _loadAllEarphoneItems(
    List<_EffectBrand> brands,
    Map<String, dynamic>? matched,
  ) async {
    final responses = <Map<String, dynamic>?>[];
    // 分批请求，避免首次打开“全部”时同时建立几十个连接。
    for (var i = 0; i < brands.length; i += 8) {
      final batch = brands.skip(i).take(8);
      responses.addAll(
        await Future.wait(
          batch.map(
            (brand) => _api.getEffectBrandDetail(
              brandId: brand.id,
              page: 1,
              pagesize: 1000,
            ),
          ),
        ),
      );
    }
    final items = _parseMatchedItems(matched);
    for (final response in responses) {
      items.addAll(_parseNestedBrandItems(response, source: '耳机'));
    }
    final known = <int>{};
    return items.where((item) => known.add(item.id)).toList();
  }

  Future<void> _switchCatalog(_SoundCatalog catalog) async {
    if (_catalog == catalog) return;
    setState(() {
      _catalog = catalog;
      _classify = null;
      _tag = null;
      _items = [];
      _brands = [];
      _selectedBrandId = null;
    });
    await _refresh();
  }

  Future<void> _selectBrand(int? brandId) async {
    setState(() {
      _selectedBrandId = brandId;
      _loading = true;
      _page = 1;
      _hasMore = true;
    });
    final list = brandId == null
        ? await _loadAllEarphoneItems(_brands, await _api.getEffectMatch())
        : _parseNestedBrandItems(
            await _api.getEffectBrandDetail(
              brandId: brandId,
              page: 1,
              pagesize: 30,
            ),
            source: '耳机',
          );
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
      _hasMore = brandId != null && list.length >= 30;
    });
  }

  Future<void> _loadMore() async {
    if (_catalog == _SoundCatalog.earphone && _selectedBrandId == null) {
      return;
    }
    setState(() => _loadingMore = true);
    final next = _page + 1;
    final resp = switch (_catalog) {
      _SoundCatalog.community => await _api.getSoundModel(
        sort: _sort,
        page: next,
        pagesize: 30,
      ),
      _SoundCatalog.artist => await _api.getArtistEffects(
        page: next,
        pagesize: 30,
      ),
      _SoundCatalog.earphone => await _api.getEffectBrandDetail(
        brandId: _selectedBrandId!,
        page: next,
        pagesize: 30,
      ),
    };
    final list = _catalog == _SoundCatalog.earphone
        ? _parseNestedBrandItems(resp, source: '耳机')
        : _parseItems(resp);
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      if (list.isEmpty) {
        _hasMore = false;
      } else {
        _page = next;
        final known = _items.map((e) => e.id).toSet();
        _items = [..._items, ...list.where((e) => !known.contains(e.id))];
        _hasMore = list.length >= 30;
      }
    });
  }

  List<KugouSoundItem> get _filteredItems {
    var list = _items;
    if (_classify != null) {
      list = list.where((e) => e.classify == _classify).toList();
    }
    if (_tag != null) {
      list = list.where((e) => e.tagName == _tag).toList();
    }
    return list;
  }

  List<String> get _availableTags {
    final tags = _items
        .where((item) => _classify == null || item.classify == _classify)
        .map((item) => item.tagName)
        .where((tag) => tag.isNotEmpty)
        .toSet();
    return [
      ..._kTagOrder.where(tags.contains),
      ...tags.where((tag) => !_kTagOrder.contains(tag)),
    ];
  }

  bool _matches(KugouSoundItem it, String kw) {
    final k = kw.toLowerCase();
    final hay =
        '${it.name} ${it.author} ${it.tagName} '
                '${it.labels.join(' ')} ${it.intro}'
            .toLowerCase();
    return hay.contains(k);
  }

  Future<void> _doSearch(String kw) async {
    final keyword = kw.trim();
    if (keyword.isEmpty) {
      showToast('请输入搜索关键词');
      return;
    }
    setState(() {
      _searching = true;
      _searchKeyword = keyword;
      _searchResults = [];
    });
    final results = <int, KugouSoundItem>{};
    if (_catalog == _SoundCatalog.earphone) {
      for (final it in _items) {
        if (_matches(it, keyword)) results.putIfAbsent(it.id, () => it);
      }
    }
    for (int p = 1; p <= 6 && _catalog != _SoundCatalog.earphone; p++) {
      final resp = _catalog == _SoundCatalog.artist
          ? await _api.getArtistEffects(page: p, pagesize: 50)
          : await _api.getSoundModel(sort: _sort, page: p, pagesize: 50);
      final list = _parseItems(resp);
      if (list.isEmpty) break;
      for (final it in list) {
        if (_matches(it, keyword)) results.putIfAbsent(it.id, () => it);
      }
    }
    if (!mounted) return;
    setState(() {
      _searching = false;
      _searchResults = results.values.toList();
    });
  }

  // ==================== 应用 ====================

  /// 依据音效名称/标签/简介关键词映射到原生均衡器预设。
  static String mapPreset(KugouSoundItem it) {
    final text = '${it.name} ${it.labels.join(' ')} ${it.intro}';
    bool has(List<String> kws) => kws.any((k) => text.contains(k));
    if (has(['重低音', '低音炮', 'bass', 'Bass', 'BASS'])) return '重低音';
    if (has(['人声', '女声', '男声', 'vocal'])) return '人声';
    if (has(['电音', '电子', 'DJ'])) return '电子';
    if (has(['摇滚', 'rock', 'Rock'])) return '摇滚';
    if (has(['高音', '解析', 'HiFi', 'HIFI', 'hifi', '清晰', '人耳'])) {
      return '高音增强';
    }
    if (has(['环绕', '3D', '现场', '影院', '声场'])) return '电子';
    switch (it.tagName) {
      case '重低音':
        return '重低音';
      case '人声':
        return '人声';
      case '环绕':
        return '电子';
      case '设备模拟':
        return '流行';
      case '趣味':
        return '电子';
      default:
        return '流行';
    }
  }

  Future<void> _apply(KugouSoundItem item) async {
    final preset = mapPreset(item);
    String route;
    if (ViperMasterService.instance.enabled) {
      // 母带链开启：路由到蝰蛇 10 段曲线（mapPreset 的键与 viperCurves 对齐）
      await ViperMasterService.instance.applyPreset(preset);
      route = '蝰蛇母带 10 段：$preset';
    } else {
      // 既有路径：系统 5 段均衡器预设
      final eq = EqualizerService.instance;
      await eq.setEnabled(true);
      await eq.applyPreset(preset);
      route = '均衡器预设：$preset';
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('sound_applied_id', item.id);
    await prefs.setString('sound_applied_name', item.name);
    if (!mounted) return;
    setState(() => _appliedId = item.id);
    showToast('已应用「${item.name}」· $route');
  }

  Future<void> _unapply() async {
    if (ViperMasterService.instance.enabled) {
      await ViperMasterService.instance.applyPreset('正常');
    } else {
      final eq = EqualizerService.instance;
      await eq.applyPreset('正常');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('sound_applied_id');
    await prefs.remove('sound_applied_name');
    if (!mounted) return;
    setState(() => _appliedId = null);
    showToast('已取消应用音效');
  }

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）：透明栏体 + 模糊
    // 背景层；筛选面板与结果列表顶部让出顶栏高度，滚动内容从模糊栏下穿过。
    final bool frost = !glassAppBarFloats() && frostAppBarFloats(context);
    final double topInset = frost ? glassTopContentInset(context) : 0;
    final Widget title = _searchMode ? _buildSearchField(cs) : const Text('音效');
    final List<Widget> actions = [
      AppIconButton(
        icon: Icon(_searchMode ? Icons.close : Icons.search),
        tooltip: _searchMode ? '退出搜索' : '搜索音效',
        onPressed: () {
          setState(() {
            _searchMode = !_searchMode;
            if (!_searchMode) {
              _searchController.clear();
              _searchResults = [];
              _searchKeyword = '';
            }
          });
        },
      ),
    ];
    return Scaffold(
      extendBodyBehindAppBar: frost,
      appBar: frost
          ? glassAppBar(context, title: title, actions: actions)
          : AppBar(title: title, actions: actions),
      body: _searchMode
          ? _buildSearchBody(cs, topInset)
          : _buildBrowseBody(cs, topInset),
    );
  }

  Widget _buildSearchField(ColorScheme cs) {
    return TextField(
      controller: _searchController,
      contextMenuBuilder: buildAppTextContextMenu,
      autofocus: true,
      textInputAction: TextInputAction.search,
      onSubmitted: _doSearch,
      decoration: InputDecoration(
        hintText: '搜索音效名称 / 作者 / 分类',
        hintStyle: TextStyle(color: cs.onSurfaceVariant),
        border: InputBorder.none,
        suffixIcon: IconButton(
          icon: const Icon(Icons.search),
          onPressed: () => _doSearch(_searchController.text),
        ),
      ),
    );
  }

  Widget _buildSearchBody(ColorScheme cs, double topInset) {
    if (_searching) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (_searchKeyword.isEmpty) {
      return Center(
        child: Text(
          '在热门/最新榜单中搜索音效',
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      );
    }
    if (_searchResults.isEmpty) {
      return Center(
        child: Text(
          '未找到与「$_searchKeyword」相关的音效',
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        AppSpacing.sm + topInset,
        0,
        AppSpacing.sm,
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.xs),
          child: Text(
            '匹配到 ${_searchResults.length} 个音效',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        for (final it in _searchResults)
          _SoundTile(
            item: it,
            applied: _appliedId == it.id,
            onApply: () => _apply(it),
            onUnapply: _unapply,
            onTap: () => _showDetail(it),
          ),
      ],
    );
  }

  Widget _buildBrowseBody(ColorScheme cs, double topInset) {
    if (_loading) {
      return const Center(child: M3ELoadingIndicator());
    }
    final list = _filteredItems;
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        SliverToBoxAdapter(
          child: topInset > 0
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: _buildFilterPanel(cs),
                )
              : _buildFilterPanel(cs),
        ),
        if (_catalog == _SoundCatalog.community &&
            _tag == null &&
            _classify == null)
          ..._buildGroupedSlivers(list)
        else
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, i) => _tileFor(list[i]),
              childCount: list.length,
            ),
          ),
        SliverToBoxAdapter(
          child: _loadingMore
              ? const Padding(
                  padding: EdgeInsets.all(AppSpacing.lg),
                  child: Center(child: M3ELoadingIndicator()),
                )
              : (_hasMore
                    ? const Gap(AppSpacing.xl)
                    : Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Center(
                          child: Text(
                            list.isEmpty ? '暂无音效' : '没有更多了',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ),
                      )),
        ),
      ],
    );
  }

  Widget _tileFor(KugouSoundItem it) => _SoundTile(
    item: it,
    applied: _appliedId == it.id,
    onApply: () => _apply(it),
    onUnapply: _unapply,
    onTap: () => _showDetail(it),
  );

  /// 全部分类时按分类分组展示，归类清晰。
  List<Widget> _buildGroupedSlivers(List<KugouSoundItem> list) {
    final groups = <String, List<KugouSoundItem>>{};
    for (final it in list) {
      final key = it.tagName.isEmpty ? '其他' : it.tagName;
      groups.putIfAbsent(key, () => []).add(it);
    }
    final orderedTags = [
      ..._kTagOrder.where(groups.containsKey),
      ...groups.keys.where((k) => !_kTagOrder.contains(k)),
    ];
    final widgets = <Widget>[];
    for (final tag in orderedTags) {
      final items = groups[tag]!;
      widgets.add(
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
            child: Row(
              children: [
                Text(tag, style: Theme.of(context).textTheme.titleSmall),
                const Gap(AppSpacing.sm),
                Text(
                  '${items.length}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      widgets.add(
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) => _tileFor(items[i]),
            childCount: items.length,
          ),
        ),
      );
    }
    return widgets;
  }

  Widget _buildFilterPanel(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainer.withValues(alpha: 0.5),
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 40,
            child: TvScrollRegion(
              memoryKey: 'tv/sounds-row-1',
              child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final entry in const [
                  (_SoundCatalog.community, '社区/蝰蛇'),
                  (_SoundCatalog.artist, '明星'),
                  (_SoundCatalog.earphone, '耳机'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: ChoiceChip(
                      label: Text(entry.$2),
                      selected: _catalog == entry.$1,
                      onSelected: (_) => _switchCatalog(entry.$1),
                    ),
                  ),
              ],
            ),
            ),
          ),
          if (_catalog == _SoundCatalog.earphone) ...[
            const Gap(AppSpacing.sm),
            if (_brands.isEmpty)
              Text(
                '暂无品牌数据',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              )
            else
              SizedBox(
                height: 40,
                child: TvScrollRegion(
                  memoryKey: 'tv/sounds-row-2',
                  child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: FilterChip(
                        label: const Text('全部'),
                        selected: _selectedBrandId == null,
                        onSelected: (_) => _selectBrand(null),
                      ),
                    ),
                    for (final brand in _brands)
                      Padding(
                        padding: const EdgeInsets.only(right: AppSpacing.sm),
                        child: FilterChip(
                          avatar: brand.logo == null
                              ? null
                              : CircleAvatar(
                                  backgroundImage: CachedNetworkImageProvider(
                                    brand.logo!,
                                  ),
                                ),
                          label: Text(brand.name),
                          selected: _selectedBrandId == brand.id,
                          onSelected: (_) => _selectBrand(brand.id),
                        ),
                      ),
                  ],
                ),
                ),
              ),
          ],
          if (_catalog == _SoundCatalog.community) ...[
            const Gap(AppSpacing.sm),
            SegmentedButton<int?>(
              segments: const [
                ButtonSegment(value: null, label: Text('全部')),
                ButtonSegment(value: 2, label: Text('蝰蛇官方')),
                ButtonSegment(value: 3, label: Text('社区')),
              ],
              selected: {_classify},
              onSelectionChanged: (v) => setState(() {
                _classify = v.first;
                _tag = null;
              }),
            ),
          ],
          const Gap(AppSpacing.sm),
          if (_catalog == _SoundCatalog.community)
            SizedBox(
              height: 40,
              child: TvScrollRegion(
                memoryKey: 'tv/sounds-row-3',
                child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: FilterChip(
                      label: const Text('全部分类'),
                      selected: _tag == null,
                      onSelected: (_) => setState(() => _tag = null),
                    ),
                  ),
                  for (final t in _availableTags)
                    Padding(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      child: FilterChip(
                        label: Text(t),
                        selected: _tag == t,
                        onSelected: (_) => setState(() => _tag = t),
                      ),
                    ),
                ],
              ),
              ),
            ),
          const Gap(AppSpacing.xs),
          Text(
            '已过滤需会员或仅 VPF 的音效；应用即时生效并持久化，重启后自动恢复。',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  void _showDetail(KugouSoundItem item) {
    final cs = Theme.of(context).colorScheme;
    showGlassM3EModalSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, AppSpacing.xl),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  _SoundIcon(item: item, size: 56),
                  const Gap(AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const Gap(AppSpacing.xs),
                        Text(
                          '${item.sourceLabel} · ${item.tagName} · ${item.author}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                        const Gap(AppSpacing.xs),
                        Text(
                          '${_formatUserCount(item.userCount)}人使用',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (item.labels.isNotEmpty) ...[
                const Gap(AppSpacing.md),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final l in item.labels)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        label: Text(l),
                      ),
                  ],
                ),
              ],
              if (item.intro.isNotEmpty) ...[
                const Gap(AppSpacing.md),
                Text(item.intro, style: Theme.of(context).textTheme.bodySmall),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: _appliedId == item.id
                    ? OutlinedButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _unapply();
                        },
                        child: const Text('取消应用'),
                      )
                    : FilledButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _apply(item);
                        },
                        child: const Text('应用'),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 音效图标：网络图 + 占位回退。
class _SoundIcon extends StatelessWidget {
  const _SoundIcon({required this.item, this.size = 48});

  final KugouSoundItem item;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final iconUrl = item.iconUrl;
    if (iconUrl == null) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: AppRadius.mdAll,
        ),
        child: Icon(
          Icons.spatial_audio_off,
          size: size * 0.5,
          color: cs.primary,
        ),
      );
    }
    return ClipRRect(
      borderRadius: AppRadius.mdAll,
      child: CachedNetworkImage(
        imageUrl: iconUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorWidget: (_, _, _) => Container(
          color: cs.surfaceContainerHighest,
          child: Icon(
            Icons.spatial_audio_off,
            size: size * 0.5,
            color: cs.primary,
          ),
        ),
      ),
    );
  }
}

/// 音效列表项：图标 + 名称/归属 + 应用按钮。
class _SoundTile extends StatelessWidget {
  const _SoundTile({
    required this.item,
    required this.applied,
    required this.onApply,
    required this.onUnapply,
    required this.onTap,
  });

  final KugouSoundItem item;
  final bool applied;
  final VoidCallback onApply;
  final VoidCallback onUnapply;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
        child: Row(
          children: [
            _SoundIcon(item: item),
            const Gap(AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                      ),
                      if (applied)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: AppSpacing.xxs,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primaryContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '已应用',
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onPrimaryContainer,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const Gap(AppSpacing.xs),
                  Text(
                    '${item.sourceLabel} · ${item.tagName} · ${item.author} · ${_formatUserCount(item.userCount)}人使用',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(
                applied ? Icons.check_circle : Icons.spatial_audio_off,
                size: 22,
              ),
              color: applied ? cs.primary : null,
              tooltip: applied ? '取消应用' : '应用',
              onPressed: applied ? onUnapply : onApply,
            ),
          ],
        ),
      ),
    );
  }
}
