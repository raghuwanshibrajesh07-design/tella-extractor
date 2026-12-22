import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../theme_controller.dart';

class SceneCard extends StatelessWidget {
  final SceneMention scene;
  final List<String> highlightTerms;
  final bool isPinned;
  final bool translucentSurface;
  final double fontScale;
  final VoidCallback onTogglePin;
  final VoidCallback onCopy;
  final VoidCallback? onDismiss;
  final bool expandFullHeight;

  const SceneCard({
    super.key,
    required this.scene,
    required this.highlightTerms,
    required this.isPinned,
    required this.translucentSurface,
    required this.fontScale,
    required this.onTogglePin,
    required this.onCopy,
    this.onDismiss,
    this.expandFullHeight = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = scheme.primary;
    final surfaceColor = translucentSurface
        ? withAlphaF(const Color(0xFF0E0E13), 0.78)
        : const Color(0xFF121217);

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: expandFullHeight ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: withAlphaF(accent, 0.14),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: withAlphaF(accent, 0.30),
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          scene.arc.toUpperCase(),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.9,
                            color: accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${scene.matchCount} ${scene.matchCount == 1 ? 'hit' : 'hits'}',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: withAlphaF(Colors.white, 0.45),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Text(
                    scene.chapter,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.2,
                      color: Color(0xFFF4F4F6),
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MiniIconButton(
                  icon: isPinned
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  color: isPinned ? accent : withAlphaF(Colors.white, 0.55),
                  tooltip: isPinned ? 'Remove from Saved' : 'Save Mention',
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onTogglePin();
                  },
                ),
                const SizedBox(width: 4),
                _MiniIconButton(
                  icon: Icons.copy_rounded,
                  color: withAlphaF(Colors.white, 0.55),
                  tooltip: 'Copy 3-paragraph scene',
                  onTap: () {
                    HapticFeedback.lightImpact();
                    onCopy();
                  },
                ),
                if (onDismiss != null) ...[
                  const SizedBox(width: 4),
                  _MiniIconButton(
                    icon: Icons.close_rounded,
                    color: withAlphaF(Colors.white, 0.38),
                    tooltip: 'Dismiss',
                    onTap: () {
                      HapticFeedback.lightImpact();
                      onDismiss!();
                    },
                  ),
                ],
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          height: 1,
          color: withAlphaF(Colors.white, 0.06),
        ),
        const SizedBox(height: 14),
        if (expandFullHeight)
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: _ParagraphList(
                scene: scene,
                highlightTerms: highlightTerms,
                accent: accent,
                fontScale: fontScale,
              ),
            ),
          )
        else
          _ParagraphList(
            scene: scene,
            highlightTerms: highlightTerms,
            accent: accent,
            fontScale: fontScale,
          ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isPinned
              ? withAlphaF(accent, 0.42)
              : withAlphaF(Colors.white, 0.085),
          width: 1,
        ),
      ),
      child: body,
    );
  }
}

class _ParagraphList extends StatelessWidget {
  final SceneMention scene;
  final List<String> highlightTerms;
  final Color accent;
  final double fontScale;

  const _ParagraphList({
    required this.scene,
    required this.highlightTerms,
    required this.accent,
    required this.fontScale,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: List.generate(scene.paragraphs.length, (i) {
        final isMatch = scene.matchedIndices.contains(i);
        final text = scene.paragraphs[i];
        return Padding(
          padding: EdgeInsets.only(
            bottom: i == scene.paragraphs.length - 1 ? 0 : 12,
          ),
          child: isMatch
              ? Container(
                  padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(color: accent, width: 2.5),
                    ),
                  ),
                  child: RichText(
                    text: TextSpan(
                      style: TextStyle(
                        fontSize: 15.2 * fontScale,
                        height: 1.65,
                        color: const Color(0xFFF6F6F9),
                        letterSpacing: 0.05,
                      ),
                      children: _buildHighlightedSpans(
                        text,
                        highlightTerms,
                        accent,
                      ),
                    ),
                  ),
                )
              : Text(
                  text,
                  style: TextStyle(
                    fontSize: 14.3 * fontScale,
                    height: 1.62,
                    color: withAlphaF(const Color(0xFFE4E4EC), 0.56),
                  ),
                ),
        );
      }),
    );
  }

  List<InlineSpan> _buildHighlightedSpans(
    String text,
    List<String> terms,
    Color accent,
  ) {
    final active = terms
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    if (active.isEmpty) {
      return [TextSpan(text: text)];
    }

    final pattern = active.map(RegExp.escape).join('|');
    final regex = RegExp(pattern, caseSensitive: false);
    final spans = <InlineSpan>[];
    int lastEnd = 0;

    for (final match in regex.allMatches(text)) {
      if (match.start > lastEnd) {
        spans.add(TextSpan(text: text.substring(lastEnd, match.start)));
      }
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
            decoration: BoxDecoration(
              color: withAlphaF(accent, 0.22),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              text.substring(match.start, match.end),
              style: TextStyle(
                fontSize: 15.2 * fontScale,
                fontWeight: FontWeight.w700,
                color: accent,
                height: 1.35,
              ),
            ),
          ),
        ),
      );
      lastEnd = match.end;
    }

    if (lastEnd < text.length) {
      spans.add(TextSpan(text: text.substring(lastEnd)));
    }
    return spans;
  }
}

class _MiniIconButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;

  const _MiniIconButton({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: withAlphaF(Colors.white, 0.05),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 17, color: color),
        ),
      ),
    );
  }
}
