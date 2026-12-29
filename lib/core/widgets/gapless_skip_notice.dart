import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../services/gapless_skip_notice_controller.dart';

/// Global, non-interactive top-center notice shown after gapless playback cuts
/// leading/trailing silence. Mounted above the Navigator in [MaterialApp.builder].
class GaplessSkipNoticeOverlay extends StatelessWidget {
  const GaplessSkipNoticeOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + 48;
    return IgnorePointer(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, top, 24, 0),
          child: ValueListenableBuilder<GaplessSkipNotice?>(
            valueListenable: GaplessSkipNoticeController.instance,
            builder: (context, notice, _) {
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                reverseDuration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) {
                  return FadeTransition(
                    opacity: animation,
                    child: ScaleTransition(
                      scale: Tween<double>(
                        begin: 0.94,
                        end: 1,
                      ).animate(animation),
                      child: child,
                    ),
                  );
                },
                layoutBuilder: (currentChild, previousChildren) {
                  return Stack(
                    alignment: Alignment.topCenter,
                    children: [...previousChildren, ?currentChild],
                  );
                },
                child: notice == null
                    ? const SizedBox.shrink(key: ValueKey('gapless-skip-none'))
                    : _GaplessSkipCard(
                        key: ValueKey<int>(notice.serial),
                        notice: notice,
                      ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _GaplessSkipCard extends StatelessWidget {
  const _GaplessSkipCard({super.key, required this.notice});

  final GaplessSkipNotice notice;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final message = formatGaplessSkipNotice(notice.skipped);
    final radius = BorderRadius.circular(24);
    final background = scheme.surfaceContainerHigh.withValues(
      alpha: dark ? 0.9 : 0.94,
    );

    return Semantics(
      container: true,
      liveRegion: true,
      label: message,
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.3 : 0.16),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: radius,
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: background,
                    borderRadius: radius,
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(
                        alpha: dark ? 0.5 : 0.65,
                      ),
                      width: 0.8,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 16, 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 24,
                          height: 24,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: scheme.primary.withValues(
                              alpha: dark ? 0.16 : 0.12,
                            ),
                          ),
                          child: Icon(
                            Icons.info_outline_rounded,
                            size: 17,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          message,
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
