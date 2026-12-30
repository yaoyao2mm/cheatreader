import 'dart:async';
import 'dart:math' as math;

import 'package:cross_file/cross_file.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:tray_manager/tray_manager.dart' as tray;
import 'package:window_manager/window_manager.dart';

import '../l10n/generated/app_localizations.dart';
import 'boss_key_hotkey_registrar.dart';
import 'platform_window_controller_base.dart';
import 'reader_control_panel.dart';
import 'reader_controller.dart';
import 'reader_custom_font.dart';
import 'reader_layout_metrics.dart';
import 'reader_localization.dart';
import 'reader_presentation.dart';
import 'reader_settings.dart';
import 'reader_shortcuts.dart';
import 'reader_text_wrapper.dart';

const _readerLocatorHighlightDuration = Duration(milliseconds: 1500);

enum _ReaderTransitionDirection { idle, forward, backward }

class CheatReaderApp extends StatelessWidget {
  const CheatReaderApp({
    super.key,
    required this.controller,
    required this.windowController,
    this.bossKeyHotkeyRegistrar,
  });

  final ReaderController controller;
  final PlatformWindowController windowController;
  final BossKeyHotkeyRegistrar? bossKeyHotkeyRegistrar;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final locale = materialLocaleForLanguageMode(
          controller.settings.languageMode,
        );
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          onGenerateTitle: (context) =>
              controller.settings.effectiveAppDisplayName,
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            scaffoldBackgroundColor: Colors.transparent,
            canvasColor: Colors.transparent,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF7F8A99),
              brightness: controller.settings.lightSettingsPanel
                  ? Brightness.light
                  : Brightness.dark,
            ),
            useMaterial3: true,
          ),
          builder: (context, child) {
            return ColoredBox(
              color: Colors.transparent,
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: ReaderSurface(
            controller: controller,
            windowController: windowController,
            bossKeyHotkeyRegistrar: bossKeyHotkeyRegistrar,
          ),
        );
      },
    );
  }
}

class ReaderSurface extends StatefulWidget {
  const ReaderSurface({
    super.key,
    required this.controller,
    required this.windowController,
    this.bossKeyHotkeyRegistrar,
  });

  final ReaderController controller;
  final PlatformWindowController windowController;
  final BossKeyHotkeyRegistrar? bossKeyHotkeyRegistrar;

  @override
  State<ReaderSurface> createState() => _ReaderSurfaceState();
}

class _ReaderSurfaceState extends State<ReaderSurface>
    with WindowListener, tray.TrayListener {
  static const Duration _readerLineTransitionDuration = Duration(
    milliseconds: 90,
  );
  OverlayEntry? _messageOverlayEntry;
  Timer? _messageTimer;
  Timer? _locatorHighlightTimer;
  Timer? _autoPageTimer;
  bool _autoPageActive = false;
  int _autoPageIntervalSeconds = ReaderSettings.defaultAutoPageIntervalSeconds;
  bool _windowListenerRegistered = false;
  bool _trayListenerRegistered = false;
  bool _trayIconShowing = false;
  String? _lastTrayMenuLocale;
  String? _lastTrayIconAssetPath;
  String? _lastTrayTooltip;
  bool _locatorHighlightVisible = false;
  late final BossKeyHotkeyRegistrar _bossKeyHotkeyRegistrar;
  ReaderShortcutKey? _requestedSystemBossKey;
  ReaderShortcutKey? _registeredSystemBossKey;
  Future<void>? _bossKeyRegistrationTask;
  Timer? _bossKeyTriggerDebounceTimer;
  Future<void> _pointerScrollTask = Future<void>.value();
  bool _storageFailureShown = false;
  final _textWrapper = ReaderTextWrapper();
  bool _disposed = false;
  DateTime? _lastForegroundRecoveryAt;
  int? _lastOneLineSourceIndex;
  int _oneLineSegmentIndex = 0;
  bool _jumpToTailOnNextOneLineSource = false;
  int? _lastMultiLineSourceIndex;
  int _multiLineSegmentIndex = 0;
  bool _jumpToTailOnNextMultiLineSource = false;
  int _visibleVisualLineCapacity = readerDefaultMultiLineVisibleLines;
  List<String> _cachedMultiLineSourceSegments = const <String>[];
  int _readerTransitionToken = 0;
  _ReaderTransitionDirection _readerTransitionDirection =
      _ReaderTransitionDirection.idle;

  @override
  void initState() {
    super.initState();
    _bossKeyHotkeyRegistrar =
        widget.bossKeyHotkeyRegistrar ?? DesktopBossKeyHotkeyRegistrar();
    widget.controller.addListener(_handleControllerChanged);
    _requestSystemBossKeyRegistration();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showStorageFailureIfNeeded();
    });
    if (widget.windowController.supportsFloatingControls) {
      windowManager.addListener(this);
      _windowListenerRegistered = true;
    }
    if (widget.windowController.supportsTrayIcon) {
      tray.trayManager.addListener(this);
      _trayListenerRegistered = true;
    }
  }

  void _handleControllerChanged() {
    _requestSystemBossKeyRegistration();
    _showStorageFailureIfNeeded();
  }

  void _showStorageFailureIfNeeded() {
    final failed = widget.controller.hasStorageFailure;
    if (failed && !_storageFailureShown) {
      _showMessage(AppLocalizations.of(context)!.storageFailure);
    }
    _storageFailureShown = failed;
  }

  void _requestSystemBossKeyRegistration() {
    final requestedKey = widget.controller.settings.shortcutBindings.bossKey;
    if (_requestedSystemBossKey == requestedKey) {
      return;
    }
    _requestedSystemBossKey = requestedKey;
    _bossKeyRegistrationTask ??= _drainSystemBossKeyRegistrations();
  }

  Future<void> _drainSystemBossKeyRegistrations() async {
    try {
      while (!_disposed) {
        final requestedKey = _requestedSystemBossKey;
        if (requestedKey == null || requestedKey == _registeredSystemBossKey) {
          return;
        }

        if (requestedKey.isDisabled) {
          await _bossKeyHotkeyRegistrar.unregister();
        } else {
          await _bossKeyHotkeyRegistrar.register(
            requestedKey,
            _handleBossKeyShortcut,
          );
        }
        if (_disposed) {
          await _bossKeyHotkeyRegistrar.unregister();
          return;
        }
        if (_requestedSystemBossKey == requestedKey) {
          _registeredSystemBossKey = requestedKey;
          return;
        }
      }
    } finally {
      _bossKeyRegistrationTask = null;
      if (!_disposed &&
          _requestedSystemBossKey != null &&
          _requestedSystemBossKey != _registeredSystemBossKey) {
        _bossKeyRegistrationTask = _drainSystemBossKeyRegistrations();
      }
    }
  }

  Size _screenSizeForCurrentDisplay(BuildContext context) {
    final view = View.maybeOf(context);
    final display = view?.display;
    if (display == null) {
      return MediaQuery.sizeOf(context);
    }

    return Size(
      display.size.width / display.devicePixelRatio,
      display.size.height / display.devicePixelRatio,
    );
  }

  Future<void> _showControlPanel() async {
    final windowController = widget.windowController;
    final controller = widget.controller;
    final screenSize = _screenSizeForCurrentDisplay(context);

    await windowController.prepareForControlPanel(screenSize: screenSize);
    if (!mounted) {
      return;
    }

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (context) {
          return ReaderControlPanel(
            controller: controller,
            windowController: windowController,
            onMessage: _showMessage,
          );
        },
      );
    } finally {
      await windowController.restoreAfterControlPanel(controller.settings);
    }
  }

  void _recoverForegroundFromActivation() {
    if (!widget.windowController.supportsFloatingControls) {
      return;
    }

    final now = DateTime.now();
    final lastRecoveryAt = _lastForegroundRecoveryAt;
    if (lastRecoveryAt != null &&
        now.difference(lastRecoveryAt) < const Duration(milliseconds: 250)) {
      return;
    }

    _lastForegroundRecoveryAt = now;
    unawaited(widget.windowController.bringToForegroundFromSystemActivation());
    if (widget.controller.settings.locatorHighlightEnabled) {
      _showLocatorHighlight();
    }
  }

  void _showLocatorHighlight() {
    if (!mounted) {
      return;
    }

    _locatorHighlightTimer?.cancel();
    setState(() {
      _locatorHighlightVisible = true;
    });
    _locatorHighlightTimer = Timer(_readerLocatorHighlightDuration, () {
      if (!mounted) {
        return;
      }
      setState(() {
        _locatorHighlightVisible = false;
      });
    });
  }

  void _showMessage(String message) {
    _messageTimer?.cancel();
    _messageOverlayEntry?.remove();

    final overlay = Overlay.of(context, rootOverlay: true);
    _messageOverlayEntry = OverlayEntry(
      builder: (context) {
        return Positioned(
          left: 0,
          right: 0,
          bottom: 24,
          child: IgnorePointer(
            child: Center(
              child: Material(
                color: Colors.transparent,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xFF111111).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Text(
                      message,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    overlay.insert(_messageOverlayEntry!);
    _messageTimer = Timer(const Duration(seconds: 2), () {
      _messageOverlayEntry?.remove();
      _messageOverlayEntry = null;
      _messageTimer = null;
    });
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

  Future<void> _handleDroppedFiles(List<XFile> files) async {
    for (final file in files) {
      final path = file.path;
      if (path.isEmpty) {
        continue;
      }

      final message = await widget.controller.importFromPath(path);
      if (!mounted) {
        return;
      }

      if (message != null) {
        _showMessage(message);
      }
      return;
    }

    _showMessage(AppLocalizations.of(context)!.importNoFiles);
  }

  void _handlePointerSignal(PointerSignalEvent signal) {
    if (signal is! PointerScrollEvent) {
      return;
    }

    _pointerScrollTask = _pointerScrollTask.then(
      (_) => _handlePointerScroll(signal.scrollDelta.dy),
    );
  }

  Future<void> _handlePointerScroll(double delta) async {
    if (!mounted || delta == 0) {
      return;
    }

    final steps = math.max(1, (delta.abs() / 56).round());
    if (delta > 0) {
      for (var index = 0; index < steps; index += 1) {
        _advanceReading();
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
      return;
    }

    for (var index = 0; index < steps; index += 1) {
      _rewindReading();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
  }

  void _advanceReading() {
    _advanceReadingInternal(animate: true);
  }

  bool _advanceReadingInternal({required bool animate}) {
    final controller = widget.controller;
    if (!controller.settings.oneLineMode) {
      return _advanceMultiLineReading(animate: animate);
    }

    final segmentCount = _visibleOneLineSegmentCount;
    if (_oneLineSegmentIndex < segmentCount - 1) {
      _prepareReaderTransition(
        _ReaderTransitionDirection.forward,
        animate: animate,
      );
      setState(() {
        _oneLineSegmentIndex += 1;
      });
      return true;
    }

    if (controller.currentLineIndex >= controller.totalLineCount - 1) {
      return false;
    }

    _prepareReaderTransition(
      _ReaderTransitionDirection.forward,
      animate: animate,
    );
    _oneLineSegmentIndex = 0;
    controller.nextLine();
    return true;
  }

  void _rewindReading() {
    _rewindReadingInternal(animate: true);
  }

  bool _rewindReadingInternal({required bool animate}) {
    final controller = widget.controller;
    if (!controller.settings.oneLineMode) {
      return _rewindMultiLineReading(animate: animate);
    }

    if (_oneLineSegmentIndex > 0) {
      _prepareReaderTransition(
        _ReaderTransitionDirection.backward,
        animate: animate,
      );
      setState(() {
        _oneLineSegmentIndex -= 1;
      });
      return true;
    }

    if (controller.currentLineIndex == 0) {
      return false;
    }

    _prepareReaderTransition(
      _ReaderTransitionDirection.backward,
      animate: animate,
    );
    _jumpToTailOnNextOneLineSource = true;
    controller.previousLine();
    return true;
  }

  bool _advanceMultiLineReading({required bool animate}) {
    final controller = widget.controller;
    final segmentCount = _cachedMultiLineSourceSegments.isEmpty
        ? 1
        : _cachedMultiLineSourceSegments.length;
    if (_multiLineSegmentIndex < segmentCount - 1) {
      _prepareReaderTransition(
        _ReaderTransitionDirection.forward,
        animate: animate,
      );
      setState(() {
        _multiLineSegmentIndex += 1;
      });
      return true;
    }

    if (controller.currentLineIndex >= controller.totalLineCount - 1) {
      return false;
    }

    _prepareReaderTransition(
      _ReaderTransitionDirection.forward,
      animate: animate,
    );
    _multiLineSegmentIndex = 0;
    controller.nextLine();
    return true;
  }

  bool _rewindMultiLineReading({required bool animate}) {
    final controller = widget.controller;
    if (_multiLineSegmentIndex > 0) {
      _prepareReaderTransition(
        _ReaderTransitionDirection.backward,
        animate: animate,
      );
      setState(() {
        _multiLineSegmentIndex -= 1;
      });
      return true;
    }

    if (controller.currentLineIndex == 0) {
      return false;
    }

    _prepareReaderTransition(
      _ReaderTransitionDirection.backward,
      animate: animate,
    );
    _jumpToTailOnNextMultiLineSource = true;
    controller.previousLine();
    return true;
  }

  int get _pageStepCount => math.max(
    1,
    _visibleVisualLineCapacity -
        widget.controller.settings.pageOverlapLineCount,
  );

  Future<bool> _advanceReadingPage() async {
    final stepCount = _pageStepCount;
    var movedAny = false;
    var animated = false;
    for (var index = 0; index < stepCount; index += 1) {
      final moved = _advanceReadingInternal(animate: !animated);
      if (!moved) {
        break;
      }
      movedAny = true;
      animated = true;
      if (index < stepCount - 1) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) {
          break;
        }
      }
    }
    return movedAny;
  }

  void _syncAutoPageTimer() {
    final settings = widget.controller.settings;
    final desiredActive = settings.autoPageEnabled;
    final desiredInterval = settings.autoPageIntervalSeconds;
    final unchanged =
        _autoPageActive == desiredActive &&
        (!desiredActive || _autoPageIntervalSeconds == desiredInterval);
    if (unchanged) {
      return;
    }

    _autoPageTimer?.cancel();
    _autoPageTimer = null;
    _autoPageActive = desiredActive;
    _autoPageIntervalSeconds = desiredInterval;
    if (!desiredActive) {
      return;
    }

    _autoPageTimer = Timer.periodic(
      Duration(seconds: desiredInterval),
      (_) => unawaited(_autoPageTick()),
    );
  }

  Future<void> _autoPageTick() async {
    if (!mounted) {
      return;
    }

    final settings = widget.controller.settings;
    final moved = settings.autoPageGranularity == ReaderAutoPageGranularity.line
        ? _advanceReadingInternal(animate: true)
        : await _advanceReadingPage();

    if (!mounted || moved || !settings.autoPageEnabled) {
      return;
    }

    widget.controller.setAutoPageEnabled(false);
    final l10n = AppLocalizations.of(context);
    if (l10n != null) {
      _showMessage(l10n.autoPageReachedEnd);
    }
  }

  void _handleAutoPageShortcut() {
    final controller = widget.controller;
    final nextEnabled = !controller.settings.autoPageEnabled;
    controller.setAutoPageEnabled(nextEnabled);
    final l10n = AppLocalizations.of(context);
    if (l10n == null) {
      return;
    }
    _showMessage(
      nextEnabled ? l10n.autoPageOnMessage : l10n.autoPageOffMessage,
    );
  }

  Future<void> _rewindReadingPage() async {
    final stepCount = _pageStepCount;
    var animated = false;
    for (var index = 0; index < stepCount; index += 1) {
      final moved = _rewindReadingInternal(animate: !animated);
      if (!moved) {
        break;
      }
      animated = true;
      if (index < stepCount - 1) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) {
          break;
        }
      }
    }
  }

  void _prepareReaderTransition(
    _ReaderTransitionDirection direction, {
    required bool animate,
  }) {
    if (!animate) {
      return;
    }

    _readerTransitionDirection = direction;
    _readerTransitionToken += 1;
  }

  int get _visibleOneLineSegmentCount {
    final segments = _cachedOneLineSegments;
    return segments.isEmpty ? 1 : segments.length;
  }

  List<String> _cachedOneLineSegments = const <String>[];

  @override
  void onWindowFocus() => _recoverForegroundFromActivation();

  @override
  void onWindowRestore() => _recoverForegroundFromActivation();

  @override
  void onWindowMove() {}

  @override
  void onWindowMoved() {}

  @override
  void onTrayIconMouseDown() {
    unawaited(widget.controller.showFromTray());
  }

  @override
  void onTrayIconRightMouseDown() {
    if (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows) {
      unawaited(tray.trayManager.popUpContextMenu());
    }
  }

  @override
  void onTrayMenuItemClick(tray.MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show_window':
        unawaited(widget.controller.showFromTray());
        return;
      case 'exit_app':
        _handleExit();
        return;
    }
  }

  Future<void> _syncTrayIcon(AppLocalizations l10n) async {
    if (!_trayListenerRegistered) {
      return;
    }

    final shouldShow = widget.controller.shouldShowTrayIcon;
    final locale = l10n.localeName;

    if (!shouldShow) {
      if (_trayIconShowing) {
        _trayIconShowing = false;
        _lastTrayMenuLocale = null;
        _lastTrayIconAssetPath = null;
        _lastTrayTooltip = null;
        await tray.trayManager.destroy();
      }
      return;
    }

    final appDisplayName = widget.controller.settings.effectiveAppDisplayName;
    final iconAssetPath = defaultTargetPlatform == TargetPlatform.windows
        ? widget.controller.settings.effectiveTrayIconIcoAssetPath
        : widget.controller.settings.effectiveTrayIconPngAssetPath;

    if (!_trayIconShowing || _lastTrayIconAssetPath != iconAssetPath) {
      await tray.trayManager.setIcon(iconAssetPath);
      _trayIconShowing = true;
      _lastTrayIconAssetPath = iconAssetPath;
    }

    if (_lastTrayTooltip != appDisplayName) {
      _lastTrayTooltip = appDisplayName;
      if (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS) {
        await tray.trayManager.setToolTip(appDisplayName);
      }
    }

    final trayMenuCacheKey = '$locale|$appDisplayName';
    if (_lastTrayMenuLocale != trayMenuCacheKey) {
      _lastTrayMenuLocale = trayMenuCacheKey;
      final menu = tray.Menu(
        items: [
          tray.MenuItem(
            key: 'show_window',
            label: l10n.trayIconShowWindow(appDisplayName),
          ),
          tray.MenuItem.separator(),
          tray.MenuItem(key: 'exit_app', label: l10n.trayIconExit),
        ],
      );
      await tray.trayManager.setContextMenu(menu);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _messageTimer?.cancel();
    _messageOverlayEntry?.remove();
    _locatorHighlightTimer?.cancel();
    _autoPageTimer?.cancel();
    _bossKeyTriggerDebounceTimer?.cancel();
    widget.controller.removeListener(_handleControllerChanged);
    _bossKeyHotkeyRegistrar.unregister();
    if (_windowListenerRegistered) {
      windowManager.removeListener(this);
    }
    if (_trayListenerRegistered) {
      tray.trayManager.removeListener(this);
      tray.trayManager.destroy();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final settings = controller.settings;
    _syncAutoPageTimer();
    final l10n = AppLocalizations.of(context)!;
    unawaited(_syncTrayIcon(l10n));
    final fontSize = readerBaseFontSize * settings.fontScale;
    final lineSpacing = settings.lineSpacing;
    final verticalPadding = settings.oneLineMode
        ? readerOneLineVerticalPadding
        : readerMultiLineVerticalPadding;
    final readerColors = resolveReaderPresentation(settings);
    final readerTextColor = readerColors.text;
    final readerBackgroundColor = readerColors.background;
    final dragIndicatorColor = readerColors.dragIndicator;
    final customFontFamily =
        settings.customFontPath == null || settings.customFontPath!.isEmpty
        ? null
        : readerCustomFontFamilyForPath(settings.customFontPath!);
    final fontFamily = switch (settings.fontFamilyPreset) {
      ReaderFontFamilyPreset.custom => customFontFamily,
      _ => null,
    };
    final fontFamilyFallback = switch (settings.fontFamilyPreset) {
      ReaderFontFamilyPreset.system ||
      ReaderFontFamilyPreset.custom => const <String>[],
      ReaderFontFamilyPreset.serif => const <String>[
        'Songti SC',
        'STSong',
        'Times New Roman',
        'Noto Serif CJK SC',
        'serif',
      ],
      ReaderFontFamilyPreset.monospace => const <String>[
        'SF Mono',
        'Menlo',
        'Consolas',
        'Courier New',
        'monospace',
      ],
    };
    final textStyle = TextStyle(
      inherit: false,
      color: readerTextColor,
      fontSize: fontSize,
      height: lineSpacing,
      letterSpacing: 0.2,
      shadows: readerColors.textShadows,
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    );

    return CallbackShortcuts(
      bindings: _buildShortcutBindings(settings),
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final estimatedLineHeight = readerTextHeightForFontScale(
              settings.fontScale,
              lineSpacing: lineSpacing,
            );
            final availableHeight = math.max(
              estimatedLineHeight,
              constraints.maxHeight - (verticalPadding * 2),
            );
            final visibleLineCapacity = settings.oneLineMode
                ? 1
                : math.max(1, (availableHeight / estimatedLineHeight).floor());
            _visibleVisualLineCapacity = visibleLineCapacity;

            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                controller.updateVisibleLineCapacity(visibleLineCapacity);
              }
            });

            final content = Material(
              type: MaterialType.transparency,
              child: SizedBox.expand(
                child: DropTarget(
                  onDragEntered: (_) => controller.setDragTargetActive(true),
                  onDragExited: (_) => controller.setDragTargetActive(false),
                  onDragDone: (details) async {
                    controller.setDragTargetActive(false);
                    await _handleDroppedFiles(details.files);
                  },
                  child: Listener(
                    onPointerSignal: _handlePointerSignal,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap:
                          settings.modeToggleTrigger ==
                              ReaderModeToggleTrigger.doubleClick
                          ? controller.toggleOneLineMode
                          : null,
                      onTertiaryTapDown:
                          settings.modeToggleTrigger ==
                              ReaderModeToggleTrigger.middleClick
                          ? (_) => controller.toggleOneLineMode()
                          : null,
                      onPanStart: (_) {
                        if (!widget.windowController.supportsFloatingControls) {
                          return;
                        }
                        unawaited(widget.windowController.startDragging());
                      },
                      onSecondaryTapDown: (_) {
                        unawaited(_showControlPanel());
                      },
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Container(
                            decoration: BoxDecoration(
                              color: readerBackgroundColor,
                              border: controller.dragTargetActive
                                  ? Border.all(
                                      color: dragIndicatorColor,
                                      width: 2,
                                    )
                                  : null,
                            ),
                            padding: EdgeInsets.symmetric(
                              horizontal: readerHorizontalPadding,
                              vertical: verticalPadding,
                            ),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final textColumnWidth = _resolveTextColumnWidth(
                                  constraints.maxWidth,
                                  settings,
                                );
                                final displayedLines = _resolveDisplayedLines(
                                  context: context,
                                  maxWidth: textColumnWidth,
                                  settings: settings,
                                  style: textStyle,
                                  visibleLineCapacity: visibleLineCapacity,
                                );
                                return ClipRect(
                                  child: Align(
                                    alignment: Alignment.center,
                                    child: SizedBox(
                                      width: textColumnWidth,
                                      child: _buildAnimatedReaderText(
                                        text: displayedLines.join('\n'),
                                        style: textStyle,
                                        maxLines: settings.oneLineMode
                                            ? 1
                                            : visibleLineCapacity,
                                        lineHeight: estimatedLineHeight,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          if (controller.dragTargetActive)
                            Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.74),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  l10n.dropPrompt,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                            ),
                          IgnorePointer(
                            child: AnimatedOpacity(
                              key: const Key('reader-locator-highlight'),
                              opacity: _locatorHighlightVisible ? 1 : 0,
                              duration: const Duration(milliseconds: 180),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: const Color(0xFFFFD166),
                                    width: 3,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(
                                        0xFFFFD166,
                                      ).withValues(alpha: 0.44),
                                      blurRadius: 18,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );

            if (widget.windowController.supportsManualResize) {
              return DragToResizeArea(
                resizeEdgeSize: 10,
                resizeEdgeColor: Colors.transparent,
                enableResizeEdges: settings.oneLineMode
                    ? const <ResizeEdge>[ResizeEdge.left, ResizeEdge.right]
                    : null,
                child: content,
              );
            }

            return content;
          },
        ),
      ),
    );
  }

  void _handleModeToggleShortcut() {
    if (widget.controller.settings.modeToggleTrigger !=
        ReaderModeToggleTrigger.keyboardShortcut) {
      return;
    }
    widget.controller.toggleOneLineMode();
  }

  Future<void> _handleBossKeyShortcut() async {
    if (widget.controller.settings.shortcutBindings.bossKey.isDisabled) return;
    if (_bossKeyTriggerDebounceTimer?.isActive ?? false) {
      return;
    }
    _bossKeyTriggerDebounceTimer = Timer(
      const Duration(milliseconds: 250),
      () {},
    );

    final willHide = !widget.controller.isBossKeyHidden;
    final l10n = AppLocalizations.of(context);
    await widget.controller.toggleBossKey();
    if (!willHide || l10n == null) {
      return;
    }

    await _syncTrayIcon(l10n);
  }

  Future<void> _handleLocateReaderShortcut() async {
    await widget.controller.locateReader();
    if (!mounted) {
      return;
    }

    if (widget.controller.settings.locatorHighlightEnabled) {
      _showLocatorHighlight();
    }
  }

  Map<ShortcutActivator, VoidCallback> _buildShortcutBindings(
    ReaderSettings settings,
  ) {
    final bindings = <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.arrowDown): _advanceReading,
      const SingleActivator(LogicalKeyboardKey.arrowUp): _rewindReading,
      const SingleActivator(LogicalKeyboardKey.pageDown): () {
        unawaited(_advanceReadingPage());
      },
      const SingleActivator(LogicalKeyboardKey.pageUp): () {
        unawaited(_rewindReadingPage());
      },
      const SingleActivator(LogicalKeyboardKey.space): _advanceReading,
      const SingleActivator(LogicalKeyboardKey.space, shift: true):
          _rewindReading,
      const SingleActivator(LogicalKeyboardKey.keyQ, control: true):
          _handleExit,
      const SingleActivator(LogicalKeyboardKey.keyQ, meta: true): _handleExit,
    };

    void addBinding(ReaderShortcutKey key, VoidCallback callback) {
      if (key.isDisabled) return;
      bindings[key.toActivator()] = callback;
    }

    final shortcuts = settings.shortcutBindings;
    for (final action in [
      ReaderShortcutAction.nextLine,
      ReaderShortcutAction.previousLine,
      ReaderShortcutAction.nextPage,
      ReaderShortcutAction.previousPage,
    ]) {
      if (shortcuts.keyForAction(action).isDisabled) {
        bindings.remove(
          ReaderShortcutBindings.defaults.keyForAction(action).toActivator(),
        );
      }
    }
    if (shortcuts.nextLine.isDisabled) {
      bindings.remove(const SingleActivator(LogicalKeyboardKey.space));
    }
    if (shortcuts.previousLine.isDisabled) {
      bindings.remove(
        const SingleActivator(LogicalKeyboardKey.space, shift: true),
      );
    }
    addBinding(shortcuts.nextLine, _advanceReading);
    addBinding(shortcuts.previousLine, _rewindReading);
    addBinding(shortcuts.nextPage, () {
      unawaited(_advanceReadingPage());
    });
    addBinding(shortcuts.previousPage, () {
      unawaited(_rewindReadingPage());
    });
    addBinding(shortcuts.toggleMode, _handleModeToggleShortcut);
    addBinding(shortcuts.bossKey, () {
      unawaited(_handleBossKeyShortcut());
    });
    addBinding(shortcuts.locateReader, () {
      unawaited(_handleLocateReaderShortcut());
    });
    addBinding(shortcuts.autoPage, _handleAutoPageShortcut);

    return bindings;
  }

  List<String> _resolveDisplayedLines({
    required BuildContext context,
    required double maxWidth,
    required ReaderSettings settings,
    required TextStyle style,
    required int visibleLineCapacity,
  }) {
    if (settings.oneLineMode) {
      _cachedMultiLineSourceSegments = const <String>[];
      _lastMultiLineSourceIndex = null;
      _multiLineSegmentIndex = 0;
      _jumpToTailOnNextMultiLineSource = false;
      return <String>[
        _resolveDisplayedOneLine(
          context: context,
          maxWidth: maxWidth,
          style: style,
        ),
      ];
    }

    _cachedOneLineSegments = const <String>[];
    _lastOneLineSourceIndex = null;
    _oneLineSegmentIndex = 0;
    _jumpToTailOnNextOneLineSource = false;

    return _resolveDisplayedMultiLine(
      context: context,
      maxWidth: maxWidth,
      style: style,
      visibleLineCapacity: visibleLineCapacity,
    );
  }

  String _resolveDisplayedOneLine({
    required BuildContext context,
    required double maxWidth,
    required TextStyle style,
  }) {
    final controller = widget.controller;

    final visibleLines = controller.visibleLines;
    final sourceLine = visibleLines.isEmpty ? '' : visibleLines.first;
    final segments = _wrapIntoSingleVisualLines(
      text: sourceLine,
      maxWidth: maxWidth,
      style: style,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      preferPunctuationLineBreaks:
          controller.settings.preferPunctuationLineBreaks,
    );
    _cachedOneLineSegments = segments;

    final sourceIndex = controller.currentLineIndex;
    var targetIndex = _oneLineSegmentIndex;
    if (_lastOneLineSourceIndex != sourceIndex) {
      targetIndex = _jumpToTailOnNextOneLineSource ? segments.length - 1 : 0;
      _jumpToTailOnNextOneLineSource = false;
      _lastOneLineSourceIndex = sourceIndex;
    }

    final clampedIndex = math.min(
      math.max(0, targetIndex),
      math.max(0, segments.length - 1),
    );
    if (clampedIndex != _oneLineSegmentIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _oneLineSegmentIndex = clampedIndex;
        });
      });
    }

    return segments[clampedIndex];
  }

  List<String> _resolveDisplayedMultiLine({
    required BuildContext context,
    required double maxWidth,
    required TextStyle style,
    required int visibleLineCapacity,
  }) {
    final controller = widget.controller;
    final sourceIndex = controller.currentLineIndex;
    final currentSourceSegments = _wrapIntoSingleVisualLines(
      text: controller.lineAt(sourceIndex),
      maxWidth: maxWidth,
      style: style,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      preferPunctuationLineBreaks:
          controller.settings.preferPunctuationLineBreaks,
    );
    _cachedMultiLineSourceSegments = currentSourceSegments;

    var targetIndex = _multiLineSegmentIndex;
    if (_lastMultiLineSourceIndex != sourceIndex) {
      targetIndex = _jumpToTailOnNextMultiLineSource
          ? currentSourceSegments.length - 1
          : 0;
      _jumpToTailOnNextMultiLineSource = false;
      _lastMultiLineSourceIndex = sourceIndex;
    }

    final clampedIndex = math.min(
      math.max(0, targetIndex),
      math.max(0, currentSourceSegments.length - 1),
    );
    if (clampedIndex != _multiLineSegmentIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _multiLineSegmentIndex = clampedIndex;
        });
      });
    }

    final displayedLines = <String>[];
    var lineIndex = sourceIndex;
    var segmentIndex = clampedIndex;
    while (displayedLines.length < visibleLineCapacity &&
        lineIndex < controller.totalLineCount) {
      final segments = lineIndex == sourceIndex
          ? currentSourceSegments
          : _wrapIntoSingleVisualLines(
              text: controller.lineAt(lineIndex),
              maxWidth: maxWidth,
              style: style,
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              preferPunctuationLineBreaks:
                  controller.settings.preferPunctuationLineBreaks,
            );
      for (
        var index = segmentIndex;
        index < segments.length && displayedLines.length < visibleLineCapacity;
        index += 1
      ) {
        displayedLines.add(segments[index]);
      }
      lineIndex += 1;
      segmentIndex = 0;
    }

    return displayedLines.isEmpty ? const <String>[''] : displayedLines;
  }

  Widget _buildAnimatedReaderText({
    required String text,
    required TextStyle style,
    required int maxLines,
    required double lineHeight,
  }) {
    final readerText = Text(
      text,
      key: ValueKey<String>('reader-text-$text-$_readerTransitionToken'),
      softWrap: false,
      maxLines: maxLines,
      overflow: TextOverflow.clip,
      style: style,
    );
    final textWidget = widget.controller.settings.textSelectionEnabled
        ? SelectionArea(child: readerText)
        : readerText;

    if (!widget.controller.settings.readingAnimationEnabled ||
        MediaQuery.disableAnimationsOf(context)) {
      return textWidget;
    }

    final directionalDistance = switch (_readerTransitionDirection) {
      _ReaderTransitionDirection.forward => lineHeight * 0.22,
      _ReaderTransitionDirection.backward => -lineHeight * 0.22,
      _ReaderTransitionDirection.idle => 0.0,
    };

    return TweenAnimationBuilder<double>(
      key: ValueKey<int>(_readerTransitionToken),
      duration: _readerLineTransitionDuration,
      curve: Curves.easeOutCubic,
      tween: Tween<double>(begin: directionalDistance, end: 0),
      child: textWidget,
      builder: (context, offsetY, child) {
        return Transform.translate(offset: Offset(0, offsetY), child: child);
      },
      onEnd: () {
        if (!mounted ||
            _readerTransitionDirection == _ReaderTransitionDirection.idle) {
          return;
        }
        setState(() {
          _readerTransitionDirection = _ReaderTransitionDirection.idle;
        });
      },
    );
  }

  double _resolveTextColumnWidth(
    double availableWidth,
    ReaderSettings settings,
  ) {
    final widthFactor = settings.readingWidthFactor.clamp(0.55, 1.0);
    return (availableWidth * widthFactor).clamp(120.0, availableWidth);
  }

  List<String> _wrapIntoSingleVisualLines({
    required String text,
    required double maxWidth,
    required TextStyle style,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required bool preferPunctuationLineBreaks,
  }) {
    return _textWrapper.wrap(
      text: text,
      maxWidth: maxWidth,
      style: style,
      textDirection: textDirection,
      textScaler: textScaler,
      preferPunctuationLineBreaks: preferPunctuationLineBreaks,
    );
  }
}

