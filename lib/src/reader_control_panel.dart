import 'dart:async';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/generated/app_localizations.dart';
import 'platform_window_controller_base.dart';
import 'reader_controller.dart';
import 'reader_custom_font.dart';
import 'reader_panel_widgets.dart';
import 'reader_presentation.dart';
import 'reader_release_checker.dart';
import 'reader_search_preview.dart';
import 'reader_settings.dart';
import 'reader_shortcuts.dart';

const XTypeGroup _fontFileTypeGroup = XTypeGroup(
  label: 'font',
  extensions: <String>['ttf', 'otf'],
  uniformTypeIdentifiers: <String>[
    'public.truetype-font',
    'public.opentype-font',
  ],
);

class ReaderControlPanel extends StatefulWidget {
  const ReaderControlPanel({
    super.key,
    required this.controller,
    required this.windowController,
    required this.onMessage,
  });

  final ReaderController controller;
  final PlatformWindowController windowController;
  final ValueChanged<String> onMessage;

  @override
  State<ReaderControlPanel> createState() => _ReaderControlPanelState();
}

class _ReaderControlPanelState extends State<ReaderControlPanel> {
  static final Uri _feedbackUri = Uri.parse(
    'https://github.com/yaoyao2mm/cheatreader/issues/new',
  );
  static final Uri _releasesUri = Uri.parse(
    'https://github.com/yaoyao2mm/cheatreader/releases',
  );

  late final ScrollController _scrollController = ScrollController();
  late final ReaderReleaseChecker _releaseChecker = ReaderReleaseChecker();
  late final TextEditingController _lineJumpController =
      TextEditingController();
  late final TextEditingController _pageJumpController =
      TextEditingController();
  late final TextEditingController _percentJumpController =
      TextEditingController();
  late final TextEditingController _searchController = TextEditingController();
  late final TextEditingController _textColorController =
      TextEditingController();
  late final TextEditingController _appDisplayNameController =
      TextEditingController();
  String? _appVersion;
  bool _isCheckingLatestVersion = false;
  String? _lastSearchQuery;
  int? _lastSearchMatchIndex;
  String? _lastSyncedAppDisplayName;
  int? _lastSyncedTextColor;
  bool _invalidHexColor = false;

  void _applyHexColor() {
    final hex = _textColorController.text.trim().replaceFirst(
      RegExp(r'^#'),
      '',
    );
    final invalid = !RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex);
    setState(() => _invalidHexColor = invalid);
    if (invalid) return;
    final color = 0xFF000000 | int.parse(hex, radix: 16);
    _textColorController.text = _formatHexColor(color);
    widget.controller.setCustomTextColorValue(color);
  }

  @override
  void initState() {
    super.initState();
    _syncAppDisplayNameController();
    unawaited(_loadAppVersion());
  }

  Future<void> _loadAppVersion() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      if (!mounted) {
        return;
      }

      setState(() {
        _appVersion = _formatAppVersion(packageInfo);
      });
    } catch (_) {
      if (!mounted) {
        return;
      }

      setState(() {
        _appVersion = '';
      });
    }
  }

  String _formatAppVersion(PackageInfo packageInfo) {
    final version = packageInfo.version.trim();
    final buildNumber = packageInfo.buildNumber.trim();

    if (version.isEmpty) {
      return buildNumber;
    }
    if (buildNumber.isEmpty) {
      return version;
    }
    return '$version+$buildNumber';
  }

  void _handleExit() {
    unawaited(_closeAfterSaving());
  }

  Future<void> _closeAfterSaving() async {
    await widget.controller.flushPendingWrites();
    if (widget.windowController.supportsFloatingControls) {
      await widget.windowController.closeWindow();
      return;
    }

    SystemNavigator.pop();
  }

  Future<void> _importFromPicker(BuildContext context) async {
    final message = await widget.controller.importFromPicker();
    if (message != null && context.mounted) {
      widget.onMessage(message);
    }
  }

  Future<void> _pickCustomFont(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      final file = await openFile(
        acceptedTypeGroups: const <XTypeGroup>[_fontFileTypeGroup],
      );
      if (file == null) {
        return;
      }

      final didLoad = await ensureReaderCustomFontLoaded(file.path);
      if (!didLoad) {
        widget.onMessage(l10n.customFontLoadFailure);
        return;
      }

      widget.controller.setCustomFont(path: file.path, displayName: file.name);
    } catch (_) {
      widget.onMessage(l10n.customFontPickFailure);
    }
  }

  Future<void> _openBookshelfEntry(BuildContext context, String path) async {
    final message = await widget.controller.openBookshelfEntry(path);
    if (message != null && context.mounted) {
      widget.onMessage(message);
    }
  }

  Future<void> _checkLatestVersion(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    if (_isCheckingLatestVersion) {
      return;
    }

    if (_appVersion == null) {
      await _loadAppVersion();
      if (!mounted) {
        return;
      }
    }

    final currentVersion = ReaderReleaseChecker.normalizeVersion(
      _appVersion ?? '',
    );
    if (currentVersion == null) {
      await _openReleasesFallback(
        fallbackMessage: l10n.latestVersionReadCurrentFailed,
        failureMessage: l10n.latestVersionCheckFailed,
      );
      return;
    }

    setState(() {
      _isCheckingLatestVersion = true;
    });

    try {
      final latestRelease = await _releaseChecker.fetchLatestRelease();
      if (!mounted) {
        return;
      }
      if (latestRelease == null) {
        await _openReleasesFallback(
          fallbackMessage: l10n.latestVersionOpenedFallback,
          failureMessage: l10n.latestVersionCheckFailed,
        );
        return;
      }

      final hasNewerVersion =
          ReaderReleaseChecker.compareVersions(
            latestRelease.version,
            currentVersion,
          ) >
          0;
      if (!hasNewerVersion) {
        widget.onMessage(l10n.alreadyLatestVersionMessage);
        return;
      }

      final didLaunch = await launchUrl(
        latestRelease.url,
        mode: LaunchMode.externalApplication,
      );
      if (!didLaunch) {
        final didLaunchFallback = await launchUrl(
          _releasesUri,
          mode: LaunchMode.externalApplication,
        );
        if (!didLaunchFallback && mounted) {
          widget.onMessage(l10n.latestVersionOpenFailure);
        }
        return;
      }
    } catch (_) {
      await _openReleasesFallback(
        fallbackMessage: l10n.latestVersionOpenedFallback,
        failureMessage: l10n.latestVersionCheckFailed,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isCheckingLatestVersion = false;
        });
      }
    }
  }

  Future<void> _openReleasesFallback({
    required String fallbackMessage,
    required String failureMessage,
  }) async {
    try {
      final didLaunch = await launchUrl(
        _releasesUri,
        mode: LaunchMode.externalApplication,
      );
      if (didLaunch) {
        if (mounted) {
          widget.onMessage(fallbackMessage);
        }
        return;
      }
    } catch (_) {
      // Fall through to the shared failure message below.
    }

    if (mounted) {
      widget.onMessage(failureMessage);
    }
  }

  Future<void> _openBugReport(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;

    try {
      final didLaunch = await launchUrl(
        _feedbackUri,
        mode: LaunchMode.externalApplication,
      );
      if (!didLaunch && context.mounted) {
        widget.onMessage(l10n.feedbackOpenFailure);
      }
    } catch (_) {
      if (context.mounted) {
        widget.onMessage(l10n.feedbackOpenFailure);
      }
    }
  }

  String _resolvedAppVersion(AppLocalizations l10n) {
    if (_appVersion == null) {
      return l10n.appVersionLoading;
    }
    if (_appVersion!.isEmpty) {
      return l10n.appVersionUnavailable;
    }
    return _appVersion!;
  }

  void _updateCustomTextColor(HSLColor Function(HSLColor current) updateColor) {
    final currentColor = HSLColor.fromColor(
      Color(widget.controller.settings.customTextColorValue),
    );
    widget.controller.setCustomTextColorValue(
      updateColor(currentColor).toColor().toARGB32(),
    );
  }

  String _textColorModeHint(AppLocalizations l10n, ReaderSettings settings) {
    return settings.textColorMode == ReaderTextColorMode.adaptive
        ? l10n.fontColorAutoHint
        : l10n.fontColorCustomHint;
  }

  String _formatHexColor(int argbValue) {
    final rgbValue = argbValue & 0x00FFFFFF;
    return '#${rgbValue.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  @override
  void dispose() {
    _releaseChecker.dispose();
    _scrollController.dispose();
    _lineJumpController.dispose();
    _pageJumpController.dispose();
    _percentJumpController.dispose();
    _searchController.dispose();
    _textColorController.dispose();
    _appDisplayNameController.dispose();
    super.dispose();
  }

  void _syncAppDisplayNameController() {
    final settings = widget.controller.settings;
    final value =
        settings.customAppDisplayName ?? settings.appDisguisePreset.displayName;
    if (_lastSyncedAppDisplayName == value) {
      return;
    }
    _lastSyncedAppDisplayName = value;
    _appDisplayNameController.text = value;
  }

  void _submitLineJump(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final lineNumber = int.tryParse(_lineJumpController.text.trim());
    if (lineNumber == null) {
      widget.onMessage(l10n.jumpInputInvalid);
      return;
    }
    if (lineNumber < 1 || lineNumber > widget.controller.totalLineCount) {
      widget.onMessage(
        l10n.jumpLineOutOfRange(widget.controller.totalLineCount),
      );
      return;
    }

    widget.controller.jumpToLineNumber(lineNumber);
    _lineJumpController.clear();
    FocusScope.of(context).unfocus();
  }

  void _submitPageJump(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final pageNumber = int.tryParse(_pageJumpController.text.trim());
    if (pageNumber == null) {
      widget.onMessage(l10n.jumpInputInvalid);
      return;
    }
    if (pageNumber < 1 || pageNumber > widget.controller.totalPageCount) {
      widget.onMessage(
        l10n.jumpPageOutOfRange(widget.controller.totalPageCount),
      );
      return;
    }

    widget.controller.jumpToPageNumber(pageNumber);
    _pageJumpController.clear();
    FocusScope.of(context).unfocus();
  }

  void _submitPercentJump(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final percent = int.tryParse(_percentJumpController.text.trim());
    if (percent == null) {
      widget.onMessage(l10n.jumpInputInvalid);
      return;
    }
    if (percent < 0 || percent > 100) {
      widget.onMessage(l10n.jumpPercentOutOfRange);
      return;
    }

    widget.controller.jumpToProgressPercent(percent);
    _percentJumpController.clear();
    FocusScope.of(context).unfocus();
  }

  void _searchMatch(BuildContext context, {required bool forward}) {
    final l10n = AppLocalizations.of(context)!;
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      widget.onMessage(l10n.searchEmptyQuery);
      return;
    }

    final isRepeatedQuery =
        _lastSearchQuery == query && _lastSearchMatchIndex != null;
    final matchedIndex = widget.controller.jumpToSearchMatch(
      query,
      forward: forward,
      anchorLineIndex: isRepeatedQuery
          ? _lastSearchMatchIndex
          : widget.controller.currentLineIndex,
      includeAnchor: !isRepeatedQuery,
    );

    if (matchedIndex == null) {
      _lastSearchQuery = null;
      _lastSearchMatchIndex = null;
      widget.onMessage(l10n.searchNotFound);
      return;
    }

    _lastSearchQuery = query;
    _lastSearchMatchIndex = matchedIndex;
    FocusScope.of(context).unfocus();
  }

  List<Widget> _buildPanelSections(BuildContext context) {
    final controller = widget.controller;
    final windowController = widget.windowController;
    final l10n = AppLocalizations.of(context)!;
    final settings = controller.settings;
    _syncAppDisplayNameController();
    final readerPresentation = resolveReaderPresentation(settings);
    final customTextColor = Color(settings.customTextColorValue);
    final customTextColorHsl = HSLColor.fromColor(customTextColor);
    if (_lastSyncedTextColor != settings.customTextColorValue) {
      _lastSyncedTextColor = settings.customTextColorValue;
      _invalidHexColor = false;
      _textColorController.text = _formatHexColor(
        settings.customTextColorValue,
      );
    }

    return [
      if (controller.hasStorageFailure) ...[
        Text(
          l10n.storageFailure,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        const SizedBox(height: 12),
      ],
      ReaderSectionTitle(title: l10n.sectionSimpleBookshelf),
      const SizedBox(height: 8),
      if (controller.bookshelf.isEmpty)
        Text(
          l10n.bookshelfEmpty,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        )
      else
        ...controller.bookshelf.map(
          (book) => ReaderBookshelfTile(
            book: book,
            isCurrent: controller.currentBook?.path == book.path,
            isStale: controller.isBookStale(book.path),
            onOpen: () => _openBookshelfEntry(context, book.path),
            onRemove: () => controller.removeBookshelfEntry(book.path),
          ),
        ),
      const SizedBox(height: 20),
      ReaderSectionTitle(title: l10n.sectionReadingPosition),
      const SizedBox(height: 8),
      DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.currentProgressSummary(controller.currentProgressPercent),
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.currentLineSummary(
                  controller.currentLineNumber,
                  controller.totalLineCount,
                ),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              ReaderReadingProgressBar(
                progress: controller.currentProgressPercent,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: ReaderPositionStatCard(
                      icon: Icons.format_list_numbered_rounded,
                      label: l10n.readingPositionLineStat,
                      value:
                          '${controller.currentLineNumber}/${controller.totalLineCount}',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ReaderPositionStatCard(
                      icon: Icons.menu_book_rounded,
                      label: l10n.readingPositionPageStat,
                      value:
                          '${controller.currentPageNumber}/${controller.totalPageCount}',
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ReaderPositionStatCard(
                      icon: Icons.track_changes_rounded,
                      label: l10n.readingPositionProgressStat,
                      value: '${controller.currentProgressPercent}%',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ReaderJumpInputRow(
                controller: _lineJumpController,
                label: l10n.jumpToLineLabel,
                hintText: l10n.jumpToLineHint(controller.totalLineCount),
                buttonLabel: l10n.jumpAction,
                icon: Icons.format_list_numbered_rounded,
                accentColor: const Color(0xFF7F8A99),
                onSubmitted: () => _submitLineJump(context),
              ),
              const SizedBox(height: 12),
              ReaderJumpInputRow(
                controller: _pageJumpController,
                label: l10n.jumpToPageLabel,
                hintText: l10n.jumpToPageHint(controller.totalPageCount),
                buttonLabel: l10n.jumpAction,
                icon: Icons.menu_book_rounded,
                accentColor: const Color(0xFF7F8A99),
                onSubmitted: () => _submitPageJump(context),
              ),
              const SizedBox(height: 12),
              ReaderJumpInputRow(
                controller: _percentJumpController,
                label: l10n.jumpToPercentLabel,
                hintText: l10n.jumpToPercentHint,
                buttonLabel: l10n.jumpAction,
                icon: Icons.track_changes_rounded,
                accentColor: const Color(0xFF7F8A99),
                onSubmitted: () => _submitPercentJump(context),
              ),
              const SizedBox(height: 12),
              ReaderSearchInputRow(
                controller: _searchController,
                label: l10n.searchLabel,
                hintText: l10n.searchHint,
                previousLabel: l10n.searchPreviousAction,
                nextLabel: l10n.searchNextAction,
                icon: Icons.search_rounded,
                onPrevious: () => _searchMatch(context, forward: false),
                onNext: () => _searchMatch(context, forward: true),
              ),
              ReaderSearchPreview(
                controller: controller,
                searchController: _searchController,
                onSelectLine: (index) {
                  controller.jumpToLineNumber(index + 1);
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 20),
      ReaderSectionTitle(title: l10n.sectionReadingSettings),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.lightSettingsPanel),
        value: settings.lightSettingsPanel,
        onChanged: controller.setLightSettingsPanel,
      ),
      const SizedBox(height: 8),
      Text(l10n.modeToggleMethod),
      const SizedBox(height: 8),
      SegmentedButton<ReaderModeToggleTrigger>(
        segments: [
          ButtonSegment(
            value: ReaderModeToggleTrigger.doubleClick,
            label: Text(l10n.triggerDoubleClick),
          ),
          ButtonSegment(
            value: ReaderModeToggleTrigger.middleClick,
            label: Text(l10n.triggerMiddleClick),
          ),
          ButtonSegment(
            value: ReaderModeToggleTrigger.keyboardShortcut,
            label: Text(l10n.triggerKeyboard),
          ),
        ],
        selected: <ReaderModeToggleTrigger>{
          controller.settings.modeToggleTrigger,
        },
        onSelectionChanged: (selection) {
          controller.setModeToggleTrigger(selection.first);
        },
      ),
      const SizedBox(height: 8),
      Text(
        l10n.currentModeSummary(
          controller.settings.oneLineMode
              ? l10n.modeSingleLine
              : l10n.modeMultiLine,
          _modeToggleTriggerLabel(l10n, controller.settings.modeToggleTrigger),
        ),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.alwaysOnTop,
        onChanged: windowController.supportsFloatingControls
            ? controller.setAlwaysOnTop
            : null,
        title: Text(l10n.alwaysOnTopTitle),
        subtitle: Text(
          windowController.supportsFloatingControls
              ? l10n.alwaysOnTopSupported
              : l10n.alwaysOnTopUnsupported,
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.hideTaskbarIcon,
        onChanged: windowController.supportsTaskbarIconVisibility
            ? controller.setHideTaskbarIcon
            : null,
        title: Text(l10n.hideTaskbarIconTitle),
        subtitle: Text(
          windowController.supportsTaskbarIconVisibility
              ? l10n.hideTaskbarIconSupported
              : l10n.hideTaskbarIconUnsupported,
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.locatorHighlightEnabled,
        onChanged: controller.setLocatorHighlightEnabled,
        title: Text(l10n.locatorHighlightTitle),
        subtitle: Text(l10n.locatorHighlightSubtitle),
      ),
      const SizedBox(height: 8),
      Text(
        l10n.appDisguiseTitle,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      const SizedBox(height: 8),
      DropdownButtonFormField<ReaderAppDisguisePreset>(
        initialValue: settings.appDisguisePreset,
        decoration: InputDecoration(
          labelText: l10n.appDisguisePresetLabel,
          isDense: true,
          filled: true,
          fillColor: Theme.of(context).colorScheme.surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.05),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF7F8A99)),
          ),
        ),
        dropdownColor: Theme.of(context).colorScheme.surfaceContainer,
        items: [
          for (final preset in ReaderAppDisguisePreset.values)
            DropdownMenuItem(
              value: preset,
              child: Text(_appDisguisePresetLabel(l10n, preset)),
            ),
        ],
        onChanged: (value) {
          if (value == null) {
            return;
          }
          controller.setAppDisguisePreset(value);
          if (settings.customAppDisplayName == null ||
              settings.customAppDisplayName!.trim().isEmpty) {
            _lastSyncedAppDisplayName = value.displayName;
            _appDisplayNameController.text = value.displayName;
          }
        },
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _appDisplayNameController,
        textInputAction: TextInputAction.done,
        maxLength: 32,
        onSubmitted: controller.setCustomAppDisplayName,
        onEditingComplete: () {
          controller.setCustomAppDisplayName(_appDisplayNameController.text);
          FocusScope.of(context).unfocus();
        },
        decoration: InputDecoration(
          labelText: l10n.appDisguiseNameLabel,
          helperText: l10n.appDisguiseSubtitle,
          counterText: '',
          isDense: true,
          filled: true,
          fillColor: Theme.of(context).colorScheme.surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(
              color: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: 0.05),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF7F8A99)),
          ),
        ),
      ),
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.transparentModeEnabled,
        onChanged: controller.setTransparentModeEnabled,
        title: Text(l10n.transparentModeTitle),
        subtitle: Text(l10n.transparentModeSubtitle),
      ),
      if (!settings.transparentModeEnabled)
        DropdownButtonFormField<ReaderBackground>(
          initialValue: settings.readerBackground,
          decoration: InputDecoration(labelText: l10n.readerBackground),
          dropdownColor: Theme.of(context).colorScheme.surface,
          items: [
            for (final bg in ReaderBackground.values)
              DropdownMenuItem(
                value: bg,
                child: Text(switch (bg) {
                  ReaderBackground.automatic => l10n.backgroundAutomatic,
                  ReaderBackground.white => l10n.backgroundWhite,
                  ReaderBackground.black => l10n.backgroundBlack,
                }),
              ),
          ],
          onChanged: (bg) {
            if (bg != null) controller.setReaderBackground(bg);
          },
        ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.transparentTextShadowEnabled,
        onChanged: controller.setTransparentTextShadowEnabled,
        title: Text(l10n.transparentTextShadowTitle),
        subtitle: Text(l10n.transparentTextShadowSubtitle),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.textSelectionEnabled,
        onChanged: controller.setTextSelectionEnabled,
        title: Text(l10n.textSelectionTitle),
        subtitle: Text(l10n.textSelectionSubtitle),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.readingAnimationEnabled,
        onChanged: controller.setReadingAnimationEnabled,
        title: Text(l10n.readingAnimationTitle),
        subtitle: Text(l10n.readingAnimationSubtitle),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.preferPunctuationLineBreaks,
        onChanged: controller.setPreferPunctuationLineBreaks,
        title: Text(l10n.punctuationLineBreaksTitle),
        subtitle: Text(l10n.punctuationLineBreaksSubtitle),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: controller.settings.autoPageEnabled,
        onChanged: controller.setAutoPageEnabled,
        title: Text(l10n.autoPageTitle),
        subtitle: Text(l10n.autoPageSubtitle),
      ),
      Text(l10n.autoPageGranularityLabel),
      const SizedBox(height: 8),
      SegmentedButton<ReaderAutoPageGranularity>(
        segments: [
          ButtonSegment(
            value: ReaderAutoPageGranularity.page,
            label: Text(l10n.autoPageGranularityPage),
          ),
          ButtonSegment(
            value: ReaderAutoPageGranularity.line,
            label: Text(l10n.autoPageGranularityLine),
          ),
        ],
        selected: <ReaderAutoPageGranularity>{
          controller.settings.autoPageGranularity,
        },
        onSelectionChanged: (selection) {
          controller.setAutoPageGranularity(selection.first);
        },
      ),
      const SizedBox(height: 12),
      ReaderSliderRow(
        label: l10n.autoPageIntervalLabel,
        value: controller.settings.autoPageIntervalSeconds.toDouble(),
        min: ReaderSettings.minAutoPageIntervalSeconds.toDouble(),
        max: ReaderSettings.maxAutoPageIntervalSeconds.toDouble(),
        divisions:
            ReaderSettings.maxAutoPageIntervalSeconds -
            ReaderSettings.minAutoPageIntervalSeconds,
        displayValue: l10n.autoPageIntervalValue(
          controller.settings.autoPageIntervalSeconds,
        ),
        onChanged: (value) =>
            controller.setAutoPageIntervalSeconds(value.round()),
      ),
      const SizedBox(height: 12),
      ReaderSliderRow(
        label: l10n.pageOverlapLabel,
        value: controller.settings.pageOverlapLineCount.toDouble(),
        min: ReaderSettings.minPageOverlapLineCount.toDouble(),
        max: ReaderSettings.maxPageOverlapLineCount.toDouble(),
        divisions:
            ReaderSettings.maxPageOverlapLineCount -
            ReaderSettings.minPageOverlapLineCount,
        displayValue: l10n.pageOverlapValue(
          controller.settings.pageOverlapLineCount,
        ),
        onChanged: (value) => controller.setPageOverlapLineCount(value.round()),
      ),
      const SizedBox(height: 12),
      Text(l10n.languageTitle),
      const SizedBox(height: 8),
      SegmentedButton<ReaderLanguageMode>(
        segments: [
          ButtonSegment(
            value: ReaderLanguageMode.system,
            label: Text(l10n.languageSystem),
          ),
          ButtonSegment(
            value: ReaderLanguageMode.simplifiedChinese,
            label: Text(l10n.languageZhHans),
          ),
          ButtonSegment(
            value: ReaderLanguageMode.english,
            label: Text(l10n.languageEnglish),
          ),
        ],
        selected: <ReaderLanguageMode>{controller.settings.languageMode},
        onSelectionChanged: (selection) {
          controller.setLanguageMode(selection.first);
        },
      ),
      const SizedBox(height: 12),
      Text(l10n.fontTitle),
      const SizedBox(height: 8),
      SegmentedButton<ReaderFontFamilyPreset>(
        segments: [
          ButtonSegment(
            value: ReaderFontFamilyPreset.system,
            label: Text(l10n.fontDefault),
          ),
          ButtonSegment(
            value: ReaderFontFamilyPreset.serif,
            label: Text(l10n.fontSerif),
          ),
          ButtonSegment(
            value: ReaderFontFamilyPreset.monospace,
            label: Text(l10n.fontMonospace),
          ),
          ButtonSegment(
            value: ReaderFontFamilyPreset.custom,
            label: Text(l10n.fontCustom),
          ),
        ],
        selected: <ReaderFontFamilyPreset>{
          controller.settings.fontFamilyPreset,
        },
        onSelectionChanged: (selection) {
          final nextPreset = selection.first;
          if (nextPreset == ReaderFontFamilyPreset.custom) {
            unawaited(_pickCustomFont(context));
            return;
          }
          controller.setFontFamilyPreset(nextPreset);
        },
      ),
      const SizedBox(height: 12),
      Text(l10n.fontColorTitle),
      const SizedBox(height: 8),
      SegmentedButton<ReaderTextColorMode>(
        segments: [
          ButtonSegment(
            value: ReaderTextColorMode.adaptive,
            label: Text(l10n.fontColorAuto),
          ),
          ButtonSegment(
            value: ReaderTextColorMode.custom,
            label: Text(l10n.fontColorCustom),
          ),
        ],
        selected: <ReaderTextColorMode>{settings.textColorMode},
        onSelectionChanged: (selection) {
          controller.setTextColorMode(selection.first);
        },
      ),
      const SizedBox(height: 8),
      Text(
        _textColorModeHint(l10n, settings),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      ReaderTextColorPreviewCard(
        label: l10n.fontColorPreviewLabel,
        sampleText: l10n.fontColorPreviewSample,
        hexValue: _formatHexColor(readerPresentation.text.toARGB32()),
        textColor: readerPresentation.text,
        textShadows: readerPresentation.textShadows,
      ),
      if (settings.textColorMode == ReaderTextColorMode.adaptive) ...[
        const SizedBox(height: 12),
        ReaderSliderRow(
          label: l10n.fontColorLightnessLabel,
          value: settings.textBrightnessFactor,
          min: ReaderSettings.minTextBrightnessFactor,
          max: ReaderSettings.maxTextBrightnessFactor,
          divisions: 13,
          displayValue: l10n.sliderPercent(
            (settings.textBrightnessFactor * 100).round(),
          ),
          onChanged: controller.setTextBrightnessFactor,
        ),
      ],
      if (settings.textColorMode == ReaderTextColorMode.custom) ...[
        const SizedBox(height: 12),
        TextField(
          key: const Key('reader-text-color-hex'),
          controller: _textColorController,
          decoration: InputDecoration(
            labelText: l10n.fontColorHexLabel,
            hintText: '#RRGGBB',
            errorText: _invalidHexColor ? l10n.fontColorHexInvalid : null,
            suffixIcon: IconButton(
              icon: const Icon(Icons.check),
              tooltip: l10n.fontColorHexApply,
              onPressed: _applyHexColor,
            ),
          ),
          onChanged: (_) {
            if (_invalidHexColor) setState(() => _invalidHexColor = false);
          },
          onSubmitted: (_) => _applyHexColor(),
        ),
        const SizedBox(height: 12),
        Text(l10n.fontColorPresetsLabel),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: readerTextColorPresets
              .map(
                (color) => ReaderTextColorPresetButton(
                  color: color,
                  isSelected: color.toARGB32() == customTextColor.toARGB32(),
                  onTap: () =>
                      controller.setCustomTextColorValue(color.toARGB32()),
                ),
              )
              .toList(growable: false),
        ),
        const SizedBox(height: 12),
        ReaderSliderRow(
          label: l10n.fontColorHueLabel,
          value: customTextColorHsl.hue,
          min: 0,
          max: 360,
          divisions: 72,
          displayValue: l10n.sliderDegrees(customTextColorHsl.hue.round()),
          onChanged: (value) {
            _updateCustomTextColor((current) => current.withHue(value));
          },
        ),
        ReaderSliderRow(
          label: l10n.fontColorSaturationLabel,
          value: customTextColorHsl.saturation,
          min: 0,
          max: 1,
          divisions: 20,
          displayValue: l10n.sliderPercent(
            (customTextColorHsl.saturation * 100).round(),
          ),
          onChanged: (value) {
            _updateCustomTextColor((current) => current.withSaturation(value));
          },
        ),
        ReaderSliderRow(
          label: l10n.fontColorLightnessLabel,
          value: customTextColorHsl.lightness,
          min: 0,
          max: 1,
          divisions: 20,
          displayValue: l10n.sliderPercent(
            (customTextColorHsl.lightness * 100).round(),
          ),
          onChanged: (value) {
            _updateCustomTextColor((current) => current.withLightness(value));
          },
        ),
      ],
      const SizedBox(height: 12),
      ReaderSliderRow(
        label: l10n.fontScaleLabel,
        value: settings.fontScale,
        min: ReaderSettings.minFontScale,
        max: ReaderSettings.maxFontScale,
        divisions: 18,
        displayValue: l10n.sliderPercent((settings.fontScale * 100).round()),
        onChanged: controller.setFontScale,
      ),
      ReaderSliderRow(
        label: l10n.lineSpacingLabel,
        value: settings.lineSpacing,
        min: ReaderSettings.minLineSpacing,
        max: ReaderSettings.maxLineSpacing,
        divisions: 8,
        displayValue: l10n.sliderMultiplier(
          settings.lineSpacing.toStringAsFixed(2),
        ),
        onChanged: controller.setLineSpacing,
      ),
      ReaderSliderRow(
        label: l10n.readingWidthLabel,
        value: settings.readingWidthFactor,
        min: ReaderSettings.minReadingWidthFactor,
        max: ReaderSettings.maxReadingWidthFactor,
        divisions: 9,
        displayValue: l10n.sliderPercent(
          (settings.readingWidthFactor * 100).round(),
        ),
        onChanged: controller.setReadingWidthFactor,
      ),
      ReaderSliderRow(
        label: l10n.windowOpacityLabel,
        value: settings.windowOpacity,
        min: ReaderSettings.minWindowOpacity,
        max: ReaderSettings.maxWindowOpacity,
        divisions: 20,
        displayValue: settings.transparentModeEnabled
            ? l10n.transparentModeOverridesOpacity
            : l10n.sliderPercent((settings.windowOpacity * 100).round()),
        onChanged: settings.transparentModeEnabled
            ? null
            : controller.setWindowOpacity,
      ),
      const SizedBox(height: 20),
      ReaderSectionTitle(title: l10n.sectionKeyboardControls),
      const SizedBox(height: 8),
      ...ReaderShortcutAction.values.map(
        (action) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: ReaderShortcutRecorder(
            key: ValueKey(action),
            label: _shortcutActionLabel(l10n, action),
            value: controller.settings.shortcutBindings.keyForAction(action),
            keyLabelBuilder: (key) => _shortcutKeyLabel(l10n, key),
            onChanged: (value) {
              final message = controller.setShortcutBinding(action, value);
              if (message != null) {
                widget.onMessage(message);
              }
            },
            onReset: () {
              final message = controller.setShortcutBinding(
                action,
                ReaderShortcutBindings.defaults.keyForAction(action),
              );
              if (message != null) widget.onMessage(message);
            },
          ),
        ),
      ),
      if (windowController.supportsBossKey)
        FilledButton.icon(
          onPressed: () {
            unawaited(controller.toggleBossKey());
            Navigator.of(context).pop();
          },
          icon: const Icon(Icons.visibility_off_outlined),
          label: Text(l10n.bossKeyHideNow),
        ),
      const SizedBox(height: 20),
      ReaderSectionTitle(title: l10n.sectionAboutApp),
      const SizedBox(height: 8),
      Card(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.appVersionLabel,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              SelectableText(
                _resolvedAppVersion(l10n),
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.reportBugTitle,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.reportBugSubtitle,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _isCheckingLatestVersion
                        ? null
                        : () => _checkLatestVersion(context),
                    icon: _isCheckingLatestVersion
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.system_update_alt_outlined),
                    label: Text(l10n.checkLatestVersionLabel),
                  ),
                  FilledButton.icon(
                    onPressed: () => _openBugReport(context),
                    icon: const Icon(Icons.bug_report_outlined),
                    label: Text(l10n.reportBugAction),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ];
  }

  String _modeToggleTriggerLabel(
    AppLocalizations l10n,
    ReaderModeToggleTrigger trigger,
  ) {
    return switch (trigger) {
      ReaderModeToggleTrigger.doubleClick => l10n.triggerDoubleClickLong,
      ReaderModeToggleTrigger.middleClick => l10n.triggerMiddleClickLong,
      ReaderModeToggleTrigger.keyboardShortcut => l10n.triggerKeyboardLong(
        _shortcutKeyLabel(
          l10n,
          widget.controller.settings.shortcutBindings.toggleMode,
        ),
      ),
    };
  }

  String _appDisguisePresetLabel(
    AppLocalizations l10n,
    ReaderAppDisguisePreset preset,
  ) {
    return switch (preset) {
      ReaderAppDisguisePreset.cheatReader => l10n.appDisguisePresetCheatReader,
      ReaderAppDisguisePreset.codeEditor => l10n.appDisguisePresetCodeEditor,
      ReaderAppDisguisePreset.devStudio => l10n.appDisguisePresetDevStudio,
      ReaderAppDisguisePreset.terminal => l10n.appDisguisePresetTerminal,
      ReaderAppDisguisePreset.notes => l10n.appDisguisePresetNotes,
    };
  }

  String _shortcutActionLabel(
    AppLocalizations l10n,
    ReaderShortcutAction action,
  ) {
    return switch (action) {
      ReaderShortcutAction.nextLine => l10n.shortcutNextLine,
      ReaderShortcutAction.previousLine => l10n.shortcutPreviousLine,
      ReaderShortcutAction.nextPage => l10n.shortcutNextPage,
      ReaderShortcutAction.previousPage => l10n.shortcutPreviousPage,
      ReaderShortcutAction.toggleMode => l10n.shortcutToggleMode,
      ReaderShortcutAction.bossKey => l10n.shortcutBossKey,
      ReaderShortcutAction.locateReader => l10n.shortcutLocateReader,
      ReaderShortcutAction.autoPage => l10n.shortcutAutoPage,
    };
  }

  String _shortcutKeyLabel(AppLocalizations l10n, ReaderShortcutKey key) {
    if (key.isDisabled) return l10n.shortcutDisabled;
    final keyLabel = switch (key) {
      ReaderShortcutKey.arrowDown => l10n.shortcutKeyArrowDown,
      ReaderShortcutKey.arrowUp => l10n.shortcutKeyArrowUp,
      ReaderShortcutKey.pageDown => l10n.shortcutKeyPageDown,
      ReaderShortcutKey.pageUp => l10n.shortcutKeyPageUp,
      ReaderShortcutKey.space => l10n.shortcutKeySpace,
      _ =>
        key.logicalKey.keyLabel.isEmpty
            ? key.logicalKey.debugName ?? key.logicalKey.keyId.toRadixString(16)
            : key.logicalKey.keyLabel,
    };
    final modifiers = <String>[
      if (key.control) 'Ctrl',
      if (key.alt) 'Alt',
      if (key.shift) 'Shift',
      if (key.meta) 'Meta',
    ];
    if (modifiers.isEmpty) {
      return keyLabel;
    }
    return [...modifiers, keyLabel].join(' + ');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final l10n = AppLocalizations.of(context)!;
        final viewportSize = MediaQuery.sizeOf(context);
        final panelWidth = math.max(
          280.0,
          math.min(420.0, viewportSize.width - 64),
        );
        final panelHeight = math.max(
          220.0,
          math.min(640.0, viewportSize.height - 64),
        );
        final controlPanelTitle = l10n.controlPanelTitle(
          widget.controller.settings.effectiveAppDisplayName,
        );
        final sectionChildren = _buildPanelSections(context);

        return Dialog(
          insetPadding: const EdgeInsets.all(32),
          backgroundColor: Theme.of(context).colorScheme.surface,
          child: SizedBox(
            width: panelWidth,
            height: panelHeight,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final useCompactLayout = constraints.maxHeight < 360;

                if (useCompactLayout) {
                  return SingleChildScrollView(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Text(
                                controlPanelTitle,
                                style: Theme.of(context).textTheme.titleLarge
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurface,
                                    ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const Icon(Icons.close),
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                              iconSize: 20,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              tooltip: MaterialLocalizations.of(
                                context,
                              ).closeButtonTooltip,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.controller.currentDisplayName.isEmpty
                              ? l10n.panelCurrentBookFallback
                              : widget.controller.currentDisplayName,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => _importFromPicker(context),
                          icon: const Icon(Icons.upload_file),
                          label: Text(l10n.importEbook),
                        ),
                        const SizedBox(height: 16),
                        ...sectionChildren,
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            onPressed: _handleExit,
                            icon: const Icon(Icons.close),
                            label: Text(l10n.quitReader),
                          ),
                        ),
                      ],
                    ),
                  );
                }

                return Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              controlPanelTitle,
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                  ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close),
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                            iconSize: 20,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            tooltip: MaterialLocalizations.of(
                              context,
                            ).closeButtonTooltip,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.controller.currentDisplayName.isEmpty
                            ? l10n.panelCurrentBookFallback
                            : widget.controller.currentDisplayName,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => _importFromPicker(context),
                        icon: const Icon(Icons.upload_file),
                        label: Text(l10n.importEbook),
                      ),
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      const SizedBox(height: 16),
                      Expanded(
                        child: Scrollbar(
                          controller: _scrollController,
                          thumbVisibility: true,
                          child: ListView(
                            controller: _scrollController,
                            padding: EdgeInsets.zero,
                            children: sectionChildren,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _handleExit,
                          icon: const Icon(Icons.close),
                          label: Text(l10n.quitReader),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
