/// 收听回顾兼容入口。
///
/// 历史上这里是 7 张静态年度总结卡；现已替换为完整的
/// [ListeningRewindPage]，保留 [ListenWrappedPage] 类名与 `db` 注入点，
/// 避免调用方和既有测试入口大面积改动。
library;

import 'package:material_ui/material_ui.dart';

import '../../data/db/listen_stats_db.dart';
import 'listening_rewind/listening_rewind_artwork.dart';
import 'listening_rewind/listening_rewind_page.dart';

class ListenWrappedPage extends StatelessWidget {
  const ListenWrappedPage({super.key, this.db, this.artworkResolver});

  final ListenStatsDb? db;
  final ListeningRewindArtworkResolver? artworkResolver;

  @override
  Widget build(BuildContext context) =>
      ListeningRewindPage(db: db, artworkResolver: artworkResolver);
}