import 'package:material_ui/material_ui.dart';

import '../core/utils/app_text_context_menu.dart';
import 'glass/glass_sheet.dart';

/// 供选取的一行歌词。[aux] 为当前显示的翻译 / 罗马音，没有则为 null。
typedef SelectableLyricLine = ({String text, String? aux});

/// 长按歌词后打开的文字选取面板，两套播放页共用。
///
/// AM 歌词是画布绘制的，系统无法在上面选字，故用标准只读文本框重排整首歌词：
/// 选取手柄、放大镜与上下文菜单（含系统注册的翻译等动作）都由文本框提供。
/// [index] 是被长按的行，打开时已选中该行正文。
Future<void> showLyricTextSelectionSheet(
  BuildContext context, {
  required List<SelectableLyricLine> lines,
  required int index,
}) {
  return showGlassModalSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: LyricTextSelectionView(lines: lines, index: index),
    ),
  );
}

class LyricTextSelectionView extends StatefulWidget {
  const LyricTextSelectionView({
    super.key,
    required this.lines,
    required this.index,
  });

  final List<SelectableLyricLine> lines;
  final int index;

  @override
  State<LyricTextSelectionView> createState() => _LyricTextSelectionViewState();
}

class _LyricTextSelectionViewState extends State<LyricTextSelectionView> {
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  late final _LyricTextController _controller;
  TextSelection? _initialSelection;
  Animation<double>? _routeAnimation;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    final StringBuffer buffer = StringBuffer();
    final List<TextRange> auxRanges = <TextRange>[];
    for (int i = 0; i < widget.lines.length; i++) {
      final SelectableLyricLine line = widget.lines[i];
      final String text = line.text.trim();
      if (text.isEmpty) continue; // 间奏等空行
      if (buffer.isNotEmpty) buffer.write('\n');
      final int start = buffer.length;
      buffer.write(text);
      if (i == widget.index) {
        _initialSelection = TextSelection(
          baseOffset: start,
          extentOffset: buffer.length,
        );
      }
      final String aux = line.aux?.trim() ?? '';
      if (aux.isEmpty) continue;
      buffer.write('\n');
      final int auxStart = buffer.length;
      buffer.write(aux);
      auxRanges.add(TextRange(start: auxStart, end: buffer.length));
    }
    _controller = _LyricTextController(buffer.toString(), auxRanges);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_routeAnimation != null || _started) return;
    // 等面板停稳再选取，否则手柄与菜单会按滑入途中的位置摆放。
    final Animation<double>? animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) {
      _selectInitialLine();
    } else {
      _routeAnimation = animation..addStatusListener(_onRouteStatus);
    }
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _selectInitialLine();
  }

  void _selectInitialLine() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final TextSelection? selection = _initialSelection;
      if (!mounted || selection == null) return;
      _focusNode.requestFocus();
      // 焦点生效后再设选区，手柄与菜单才会显示。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final EditableTextState? editable = _findEditable();
        if (editable == null) return;
        editable.userUpdateTextEditingValue(
          editable.textEditingValue.copyWith(selection: selection),
          SelectionChangedCause.longPress,
        );
        editable.bringIntoView(selection.base);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (editable.mounted) editable.showToolbar();
        });
        WidgetsBinding.instance.scheduleFrame();
      });
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  EditableTextState? _findEditable() {
    if (!mounted) return null;
    EditableTextState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onRouteStatus);
    _focusNode.dispose();
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      focusNode: _focusNode,
      scrollController: _scrollController,
      contextMenuBuilder: buildAppTextContextMenu,
      readOnly: true,
      showCursor: false,
      maxLines: null,
      expands: true,
      textAlignVertical: TextAlignVertical.top,
      strutStyle: StrutStyle.disabled,
      style: Theme.of(context).textTheme.titleMedium?.copyWith(height: 1.7),
      decoration: InputDecoration(
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: EdgeInsets.fromLTRB(
          24,
          8,
          24,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
      ),
    );
  }
}

/// 副行用较小较淡的字，正文沿用基础样式。
class _LyricTextController extends TextEditingController {
  _LyricTextController(String text, this.auxRanges) : super(text: text);

  final List<TextRange> auxRanges;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final ThemeData theme = Theme.of(context);
    final TextStyle auxStyle = TextStyle(
      fontSize: theme.textTheme.bodyMedium?.fontSize,
      color: theme.colorScheme.onSurfaceVariant,
    );
    final List<TextSpan> spans = <TextSpan>[];
    int offset = 0;
    for (final TextRange range in auxRanges) {
      spans.add(TextSpan(text: text.substring(offset, range.start)));
      spans.add(TextSpan(text: range.textInside(text), style: auxStyle));
      offset = range.end;
    }
    spans.add(TextSpan(text: text.substring(offset)));
    return TextSpan(style: style, children: spans);
  }
}
