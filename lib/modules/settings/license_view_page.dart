import '../../core/theme/app_dimens.dart';
import '../../core/layout/page_layout.dart';
import '../../core/utils/app_text_context_menu.dart';
import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:flutter/services.dart';
import '../../widgets/scroll_aware_app_bar.dart';

/// 展示本应用自身许可证（GNU AGPL-3.0）全文。
///
/// 与设置页「开源许可」（showLicensePage，展示第三方依赖许可）不同，
/// 此页展示的是本应用仓库根目录 `LICENSE` 文件（asset 键为 `LICENSE`）。
class LicenseViewPage extends StatefulWidget {
  const LicenseViewPage({super.key});

  @override
  State<LicenseViewPage> createState() => _LicenseViewPageState();
}

class _LicenseViewPageState extends State<LicenseViewPage> {
  String _text = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final text = await rootBundle.loadString('LICENSE');
      if (!mounted) return;
      setState(() => _text = text);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '许可证文件加载失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）：透明栏体 + 模糊
    // 背景层；许可证正文顶部让出顶栏高度，滚动内容从模糊栏下穿过。
    final bool frost = !glassAppBarFloats() && frostAppBarFloats(context);
    final double topInset = frost ? glassTopContentInset(context) : 0;
    return Scaffold(
      extendBodyBehindAppBar: frost,
      appBar: frost
          ? glassAppBar(
              context,
              leading: glassBackLeading(context),
              title: const Text('本应用许可证'),
            )
          : AppBar(
              leading: glassBackLeading(context),
              title: const Text('本应用许可证'),
            ),
      body: ContentWidth(
        maxWidth: AppLayout.readableMaxWidth,
        child: _error != null
          ? Center(child: Text(_error!))
          : _text.isEmpty
              ? const Center(child: M3ELoadingIndicator())
              : SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(16, 12 + topInset, 16, 24),
                  child: SelectableText(
                    _text,
                    contextMenuBuilder: buildAppTextContextMenu,
                    style: theme.textTheme.bodySmall?.copyWith(
                      height: 1.5),
                    ),
                  ),
                ),
    );
  }
}
