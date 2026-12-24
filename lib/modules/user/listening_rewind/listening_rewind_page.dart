/// 收听回顾：参考库 Mornye 的沉浸式故事页、入口与分享。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../../core/services/listen_stats_record_service.dart';
import '../../../core/services/player_frame_driver.dart';
import '../../../core/utils/app_toast.dart';
import '../../../core/utils/artwork_color_extractor.dart';
import '../../../data/db/listen_stats_db.dart';
import '../../../widgets/glass/glass_sheet.dart';
import '../../../widgets/player_artwork_image.dart';
import '../../share/share_card_export.dart';
import '../../share/share_card_visuals.dart';
import 'listening_rewind.dart';
import 'listening_rewind_artwork.dart';
import 'listening_rewind_source.dart';

part 'listening_rewind_story.dart';
part 'listening_rewind_slides.dart';
part 'listening_rewind_widgets.dart';
part 'listening_rewind_share_card.dart';

class _RewindSelection {
  const _RewindSelection(this.period, this.year);

  final ListeningRewindPeriod period;
  final int? year;
}

/// 区间名称：滚动窗口固定文案；自然年按当前年显示「至今」，往年显示年份。
String listeningRewindPeriodLabel(
  ListeningRewindPeriod period, {
  int? year,
  DateTime? now,
}) {
  final currentYear = (now ?? DateTime.now()).year;
  switch (period) {
    case ListeningRewindPeriod.weeks:
      return '最近 4 周';
    case ListeningRewindPeriod.quarter:
      return '最近 3 个月';
    case ListeningRewindPeriod.halfYear:
      return '最近 6 个月';
    case ListeningRewindPeriod.year:
      final y = year ?? currentYear;
      return y == currentYear ? '$y 年至今' : '$y 年';
  }
}

/// 打开入口：先选择回顾时间段/年份，再播放全屏回顾故事。
Future<void> showListeningRewind(
  BuildContext context, {
  ListenStatsDb? db,
  DateTime? now,
  ListeningRewindArtworkResolver? artworkResolver,
}) async {
  final nowValue = now ?? DateTime.now();
  final resolvedDb = db ?? ListenStatsDb.instance;
  List<int> years;
  try {
    years = await ListeningRewindSource(resolvedDb).availableYears();
  } catch (_) {
    years = const [];
  }
  if (!context.mounted) return;
  final currentYear = nowValue.year;
  final defaultYear = years.contains(currentYear)
      ? currentYear
      : (years.isNotEmpty ? years.first : currentYear);
  _RewindSelection? choice;
  if (years.isEmpty) {
    choice = const _RewindSelection(ListeningRewindPeriod.year, null);
  } else {
    choice = await showGlassM3EModalSheet<_RewindSelection>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _RewindPeriodSheet(
        years: years,
        currentYear: currentYear,
        defaultYear: defaultYear,
      ),
    );
  }
  if (choice == null || !context.mounted) return;
  await Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => ListeningRewindPage(
        db: db,
        now: now,
        artworkResolver: artworkResolver,
        initialPeriod: choice!.period,
        initialYear: choice.year,
      ),
    ),
  );
}

/// 首次进入的时段选择弹层（参考库的「选择时间段」）。
class _RewindPeriodSheet extends StatelessWidget {
  const _RewindPeriodSheet({
    required this.years,
    required this.currentYear,
    required this.defaultYear,
  });

  final List<int> years;
  final int currentYear;
  final int defaultYear;

  static const Map<ListeningRewindPeriod, IconData> _icons = {
    ListeningRewindPeriod.weeks: Icons.today,
    ListeningRewindPeriod.quarter: Icons.date_range,
    ListeningRewindPeriod.halfYear: Icons.event_outlined,
    ListeningRewindPeriod.year: Icons.auto_awesome,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final otherYears = [
      for (final year in years)
        if (year != defaultYear) year,
    ];
    Widget group(List<Widget> children) => Material(
      color: colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
    List<Widget> rows(List<Widget> items) => [
      for (final (index, item) in items.indexed) ...[
        if (index > 0)
          Divider(
            height: 1,
            indent: 56,
            color: colors.outlineVariant.withValues(alpha: 0.4),
          ),
        item,
      ],
    ];
    final now = DateTime(currentYear);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Text(
                '选择时间段',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            group(
              rows([
                for (final period in ListeningRewindPeriod.values)
                  ListTile(
                    key: ValueKey<String>('rewind_period_${period.name}'),
                    leading: Icon(_icons[period]),
                    title: Text(
                      listeningRewindPeriodLabel(
                        period,
                        year: period == ListeningRewindPeriod.year
                            ? defaultYear
                            : null,
                        now: now,
                      ),
                    ),
                    onTap: () => Navigator.of(context).pop(
                      _RewindSelection(
                        period,
                        period == ListeningRewindPeriod.year
                            ? defaultYear
                            : null,
                      ),
                    ),
                  ),
              ]),
            ),
            if (otherYears.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                child: Text(
                  '往年回顾',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              group(
                rows([
                  for (final year in otherYears)
                    ListTile(
                      key: ValueKey<String>('rewind_year_$year'),
                      leading: const Icon(Icons.calendar_month_outlined),
                      title: Text(
                        listeningRewindPeriodLabel(
                          ListeningRewindPeriod.year,
                          year: year,
                          now: now,
                        ),
                      ),
                      onTap: () => Navigator.of(context).pop(
                        _RewindSelection(ListeningRewindPeriod.year, year),
                      ),
                    ),
                ]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 年度回顾/收听回顾故事页。
class ListeningRewindPage extends StatefulWidget {
  const ListeningRewindPage({
    super.key,
    this.db,
    this.now,
    this.artworkResolver,
    this.initialPeriod = ListeningRewindPeriod.year,
    this.initialYear,
  });

  /// 测试注入；缺省使用进程内共享 [ListenStatsDb.instance]。
  final ListenStatsDb? db;

  /// 测试注入的“当前时间”；缺省 [DateTime.now]。
  final DateTime? now;

  /// 测试注入的封面补全器；缺省从播放历史与在线歌曲详情补全。
  final ListeningRewindArtworkResolver? artworkResolver;

  /// 从入口弹层带入的时间段；默认自然年。
  final ListeningRewindPeriod initialPeriod;

  /// 指定自然年；null 时按当年有数据选当年，否则回落到最近有数据年份。
  final int? initialYear;

  @override
  State<ListeningRewindPage> createState() => _ListeningRewindPageState();
}

class _ListeningRewindPageState extends State<ListeningRewindPage> {
  late final ListenStatsDb _db;
  late final ListeningRewindSource _source;
  late final ListeningRewindArtworkResolver _artworkResolver;
  late ListeningRewindPeriod _period;

  bool _loading = true;
  bool _error = false;
  ListeningRewind? _rewind;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _db = widget.db ?? ListenStatsDb.instance;
    _source = ListeningRewindSource(_db);
    _artworkResolver =
        widget.artworkResolver ?? ListeningRewindArtworkResolver();
    _period = widget.initialPeriod;
    unawaited(
      ListenStatsRecordService.instance.syncRecordingEnabledFromPrefs(),
    );
    unawaited(_loadInitial());
  }

  Future<void> _loadInitial() async {
    try {
      final years = await _source.availableYears();
      if (!mounted) return;
      if (years.isEmpty) {
        setState(() {
          _loading = false;
          _rewind = null;
        });
        return;
      }
      int? year;
      if (_period == ListeningRewindPeriod.year) {
        final current = _now.year;
        if (widget.initialYear != null && years.contains(widget.initialYear)) {
          year = widget.initialYear;
        } else if (years.contains(current)) {
          year = current;
        } else {
          year = years.first;
        }
      }
      final rewind = await _source.read(
        period: _period,
        year: year,
        now: _now,
      );
      if (!mounted) return;
      setState(() {
        _rewind = rewind;
        _loading = false;
      });
      unawaited(_enrichArtwork(rewind));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
        _rewind = null;
      });
    }
  }

  Future<void> _enrichArtwork(ListeningRewind rewind) async {
    try {
      final enriched = await _artworkResolver.enrich(rewind);
      if (!mounted || !identical(_rewind, rewind)) return;
      setState(() => _rewind = enriched);
    } catch (_) {
      // 封面补全失败不影响回顾浏览，继续显示已有数据/占位图。
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final foreground = colors.onSurface;
    return ValueListenableBuilder<bool>(
      valueListenable: ListenStatsRecordService.recordingEnabled,
      builder: (context, recordingEnabled, _) {
        Widget body;
        if (_loading) {
          body = const Center(child: M3ELoadingIndicator());
        } else if (_error) {
          body = _RewindMessage(
            text: '无法加载你的回顾',
            foreground: foreground,
          );
        } else {
          final rewind = _rewind;
          if (rewind == null || rewind.isEmpty) {
            body = _RewindMessage(
              text: recordingEnabled
                  ? '此时间段收听不足。使用内置播放器播放一些音乐。'
                  : '此期间的聆听记录还不够，且“记录聆听”已关闭，因此不会添加新内容。请在“聆听统计”中将其打开。',
              foreground: foreground,
            );
          } else {
            body = _RewindStory(
              rewind: rewind,
              period: _period,
              now: _now,
            );
          }
        }
        return Scaffold(backgroundColor: colors.surface, body: body);
      },
    );
  }
}

/// 空态/错误提示，与参考库一致：居中一行文字 + 右上角关闭。
class _RewindMessage extends StatelessWidget {
  const _RewindMessage({required this.text, required this.foreground});

  final String text;
  final Color foreground;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Stack(
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: foreground),
            ),
          ),
        ),
        PositionedDirectional(
          top: 8,
          end: 8,
          child: _CloseButton(color: foreground),
        ),
      ],
    ),
  );
}

class _CloseButton extends StatelessWidget {
  const _CloseButton({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final compact = _isCompactLandscape(context);
    return IconButton(
      tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
      icon: Icon(Icons.close, color: color, size: compact ? 22 : null),
      padding: compact ? EdgeInsets.zero : null,
      constraints: compact
          ? const BoxConstraints.tightFor(width: 40, height: 40)
          : null,
      visualDensity: compact ? VisualDensity.compact : null,
      style: compact
          ? IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )
          : null,
      onPressed: () => Navigator.of(context).maybePop(),
    );
  }
}

Rect? _rectOf(BuildContext? context) {
  final box = context?.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

void _showShareResult(ShareCardExportResult result) {
  switch (result.status) {
    case ShareCardExportStatus.shared:
      showToast('已打开系统分享');
      break;
    case ShareCardExportStatus.savedToFile:
      showToast('图片已保存');
      break;
    case ShareCardExportStatus.savedToGallery:
      showToast('已保存到相册');
      break;
    case ShareCardExportStatus.cancelled:
      break;
  }
}