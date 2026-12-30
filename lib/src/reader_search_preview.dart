import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/generated/app_localizations.dart';
import 'reader_controller.dart';

class ReaderSearchPreview extends StatefulWidget {
  const ReaderSearchPreview({
    super.key,
    required this.controller,
    required this.searchController,
    required this.onSelectLine,
    this.pageSize = defaultPageSize,
  });

  static const int defaultPageSize = 20;

  final ReaderController controller;
  final TextEditingController searchController;
  final ValueChanged<int> onSelectLine;
  final int pageSize;

  @override
  State<ReaderSearchPreview> createState() => _ReaderSearchPreviewState();
}

class _ReaderSearchPreviewState extends State<ReaderSearchPreview> {
  String _cachedQuery = '';
  int _cachedContentRevision = -1;
  List<int> _cachedMatches = const <int>[];
  int _pageIndex = 0;

  @override
  void initState() {
    super.initState();
    widget.searchController.addListener(_handleInputsChanged);
    widget.controller.addListener(_handleInputsChanged);
    _syncMatches(resetPageOnChange: true);
  }

  @override
  void didUpdateWidget(covariant ReaderSearchPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchController != widget.searchController) {
      oldWidget.searchController.removeListener(_handleInputsChanged);
      widget.searchController.addListener(_handleInputsChanged);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleInputsChanged);
      widget.controller.addListener(_handleInputsChanged);
    }
    _syncMatches(resetPageOnChange: true);
  }

  @override
  void dispose() {
    widget.searchController.removeListener(_handleInputsChanged);
    widget.controller.removeListener(_handleInputsChanged);
    super.dispose();
  }

  void _handleInputsChanged() {
    final changed = _syncMatches(resetPageOnChange: true);
    if (changed && mounted) {
      setState(() {});
    }
  }

  bool _syncMatches({required bool resetPageOnChange}) {
    final query = widget.searchController.text.trim();
    final contentRevision = widget.controller.contentRevision;
    if (query == _cachedQuery && contentRevision == _cachedContentRevision) {
      return false;
    }

    _cachedQuery = query;
    _cachedContentRevision = contentRevision;
    _cachedMatches = query.isEmpty
        ? const <int>[]
        : widget.controller.searchMatchingLines(query, limit: null);
    if (resetPageOnChange) {
      _pageIndex = 0;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _syncMatches(resetPageOnChange: true);
    if (_cachedQuery.isEmpty) {
      return const SizedBox.shrink();
    }

    final l10n = AppLocalizations.of(context)!;
    if (_cachedMatches.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(l10n.searchNotFound),
      );
    }

    final effectivePageSize = math.max(1, widget.pageSize);
    final totalMatches = _cachedMatches.length;
    final totalPages = (totalMatches + effectivePageSize - 1) ~/ effectivePageSize;
    final safePageIndex = _pageIndex.clamp(0, totalPages - 1);
    final startIndex = safePageIndex * effectivePageSize;
    final endIndex = math.min(totalMatches, startIndex + effectivePageSize);
    final pageMatches = _cachedMatches.sublist(startIndex, endIndex);
    final pattern = RegExp(RegExp.escape(_cachedQuery), caseSensitive: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          totalPages > 1
              ? l10n.searchPreviewPageSummary(
                  totalMatches,
                  safePageIndex + 1,
                  totalPages,
                )
              : l10n.searchPreviewSummary(totalMatches),
          key: const Key('search-preview-summary'),
          style: Theme.of(context).textTheme.labelLarge,
        ),
        if (totalPages > 1) ...[
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 360;
              final onPrevious = safePageIndex > 0
                  ? () => setState(() => _pageIndex = safePageIndex - 1)
                  : null;
              final onNext = safePageIndex < totalPages - 1
                  ? () => setState(() => _pageIndex = safePageIndex + 1)
                  : null;

              return Row(
                children: [
                  if (compact)
                    Tooltip(
                      message: l10n.searchPreviewPreviousPage,
                      child: OutlinedButton(
                        key: const Key('search-preview-prev-page'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(44, 36),
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: onPrevious,
                        child: const Icon(Icons.chevron_left_rounded, size: 18),
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      key: const Key('search-preview-prev-page'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: onPrevious,
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      label: Text(l10n.searchPreviewPreviousPage),
                    ),
                  Expanded(
                    child: Text(
                      l10n.searchPreviewPageIndicator(
                        safePageIndex + 1,
                        totalPages,
                      ),
                      key: const Key('search-preview-page-indicator'),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (compact)
                    Tooltip(
                      message: l10n.searchPreviewNextPage,
                      child: OutlinedButton(
                        key: const Key('search-preview-next-page'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(44, 36),
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: onNext,
                        child: const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                        ),
                      ),
                    )
                  else
                    OutlinedButton.icon(
                      key: const Key('search-preview-next-page'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: onNext,
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      label: Text(l10n.searchPreviewNextPage),
                    ),
                ],
              );
            },
          ),
        ],
        ...pageMatches.map((index) {
          final line = widget.controller.lineAt(index);
          final match = pattern.firstMatch(line);
          final start = math.max(0, (match?.start ?? 0) - 36);
          final end = math.min(line.length, (match?.end ?? start) + 100);
          return Material(
            type: MaterialType.transparency,
            child: ListTile(
              key: ValueKey('search-result-$index'),
              contentPadding: EdgeInsets.zero,
              subtitle: Text(l10n.searchResultLine(index + 1)),
              title: Text.rich(
                TextSpan(
                  children: [
                    if (start > 0) const TextSpan(text: '…'),
                    TextSpan(
                      text: line.substring(start, match?.start ?? start),
                    ),
                    if (match != null)
                      TextSpan(
                        text: line.substring(match.start, match.end),
                        style: TextStyle(
                          color: Theme.of(
                            context,
                          ).colorScheme.onPrimaryContainer,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.primaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    TextSpan(text: line.substring(match?.end ?? start, end)),
                    if (end < line.length) const TextSpan(text: '…'),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => widget.onSelectLine(index),
            ),
          );
        }),
      ],
    );
  }
}
