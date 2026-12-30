import 'dart:io';

import 'package:cheatreader/src/platform_window_controller_base.dart';
import 'package:cheatreader/src/reader_book.dart';
import 'package:cheatreader/src/reader_controller.dart';
import 'package:cheatreader/src/reader_file_bookmark_service.dart';
import 'package:cheatreader/src/reader_import_service.dart';
import 'package:cheatreader/src/reader_library_storage.dart';
import 'package:cheatreader/src/reader_preferences.dart';
import 'package:cheatreader/src/reader_settings.dart';
import 'package:cheatreader/src/reader_shortcuts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReaderController', () {
    test('failed settings saves recover on the next queued change', () async {
      final store = _FailingPreferencesStore();
      final controller = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );
      await controller.initialize();
      store.failSettings = true;
      controller.setLightSettingsPanel(true);
      await controller.flushPendingWrites();
      expect(controller.hasStorageFailure, isTrue);

      store.failSettings = false;
      controller.setFontScale(1.2);
      controller.setFontScale(0.8);
      await controller.flushPendingWrites();
      expect(controller.hasStorageFailure, isFalse);
      final saved = (await store.loadSnapshot()).settings;
      expect(saved.lightSettingsPanel, isTrue);
      expect(saved.fontScale, 0.8);
    });

    test('a book still restores when its progress cannot be saved', () async {
      final store = _FailingPreferencesStore();
      final storage = MemoryReaderLibraryStorage();
      final importer = FakeReaderImportService(
        files: {'/book.txt': 'First\nSecond\nThird'},
        managedFiles: storage.files,
      );
      ReaderController createController() => ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importer,
        libraryStorage: storage,
      );
      final original = createController();
      await original.initialize();
      await original.importFromPath('/book.txt');
      original.nextLine();
      await original.flushPendingWrites();

      store.failBooks = true;
      final restored = createController();
      await restored.initialize();
      expect(restored.hasImportedBook, isTrue);
      expect(restored.currentLineNumber, 2);
      expect(restored.hasStorageFailure, isTrue);
      await restored.removeBookshelfEntry('/book.txt');
      expect(restored.bookshelf, hasLength(1));
      expect(storage.files, hasLength(1));

      store.failBooks = false;
      restored.nextLine();
      await restored.flushPendingWrites();
      expect(restored.hasStorageFailure, isFalse);
      expect(
        (await store.loadSnapshot()).bookshelf.single.lastReadLineIndex,
        2,
      );
    });

    test(
      'picker write failure preserves the previous book and position',
      () async {
        final storage = _FailingReaderLibraryStorage();
        final controller = ReaderController(
          initialContent: 'fallback',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(
            files: {'/old.txt': 'first\nsecond\nthird', '/new.txt': 'short'},
            pickedPath: '/new.txt',
          ),
          libraryStorage: storage,
        );
        await controller.initialize();
        await controller.importFromPath('/old.txt');
        controller.jumpToLineNumber(3);
        storage.fail = true;
        expect(await controller.importFromPicker(), isNotNull);
        expect(controller.currentBook!.path, '/old.txt');
        expect(controller.currentLineIndex, 2);
        expect(controller.visibleText, 'third');
      },
    );

    test('clamps line and page navigation to content bounds', () async {
      final controller = ReaderController(
        initialContent: 'A\nB\nC\nD\nE',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.updateVisibleLineCapacity(2);

      controller.previousLine();
      expect(controller.currentLineIndex, 0);

      controller.nextLine();
      expect(controller.currentLineIndex, 1);

      controller.nextPage();
      expect(controller.currentLineIndex, 3);

      controller.nextPage();
      expect(controller.currentLineIndex, 4);

      controller.previousPage();
      expect(controller.currentLineIndex, 2);
    });

    test('jumps to requested line number and clamps page metadata', () async {
      final controller = ReaderController(
        initialContent: 'A\nB\nC\nD\nE\nF\nG',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.updateVisibleLineCapacity(3);

      expect(controller.currentLineNumber, 1);
      expect(controller.currentPageNumber, 1);
      expect(controller.totalPageCount, 3);

      controller.jumpToLineNumber(5);

      expect(controller.currentLineIndex, 4);
      expect(controller.currentLineNumber, 5);
      expect(controller.currentPageNumber, 2);

      controller.jumpToLineNumber(99);

      expect(controller.currentLineIndex, 6);
      expect(controller.currentLineNumber, 7);
      expect(controller.currentPageNumber, 3);
    });

    test('jumps to requested page number using visible line count', () async {
      final controller = ReaderController(
        initialContent: 'A\nB\nC\nD\nE\nF\nG\nH\nI',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.updateVisibleLineCapacity(4);

      controller.jumpToPageNumber(2);
      expect(controller.currentLineIndex, 4);
      expect(controller.currentPageNumber, 2);

      controller.jumpToPageNumber(99);
      expect(controller.currentLineIndex, 8);
      expect(controller.currentPageNumber, 3);
    });

    test('jumps to requested progress percent across the full book', () async {
      final controller = ReaderController(
        initialContent: 'A\nB\nC\nD\nE\nF\nG\nH\nI',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();

      expect(controller.currentProgressPercent, 0);

      controller.jumpToProgressPercent(50);
      expect(controller.currentLineIndex, 4);
      expect(controller.currentProgressPercent, 50);

      controller.jumpToProgressPercent(100);
      expect(controller.currentLineIndex, 8);
      expect(controller.currentProgressPercent, 100);
    });

    test(
      'search jumps to next and previous matching lines with wrap-around',
      () async {
        final controller = ReaderController(
          initialContent: 'Alpha\nBeta target\nGamma\ntarget delta',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(),
          libraryStorage: MemoryReaderLibraryStorage(),
        );

        await controller.initialize();

        final first = controller.jumpToSearchMatch('target', forward: true);
        expect(first, 1);
        expect(controller.currentLineIndex, 1);

        final second = controller.jumpToSearchMatch(
          'target',
          forward: true,
          anchorLineIndex: first,
          includeAnchor: false,
        );
        expect(second, 3);
        expect(controller.currentLineIndex, 3);

        final wrapped = controller.jumpToSearchMatch(
          'target',
          forward: true,
          anchorLineIndex: second,
          includeAnchor: false,
        );
        expect(wrapped, 1);

        final previous = controller.jumpToSearchMatch(
          'target',
          forward: false,
          anchorLineIndex: wrapped,
          includeAnchor: false,
        );
        expect(previous, 3);
        expect(controller.currentLineIndex, 3);
      },
    );

    test('entering one-line mode prefers a nearby non-empty line', () async {
      final controller = ReaderController(
        initialContent: '\n\n第一段\n第二段',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.updateVisibleLineCapacity(3);

      expect(controller.currentLineIndex, 0);
      controller.toggleOneLineMode();

      expect(controller.settings.oneLineMode, isTrue);
      expect(controller.currentLineIndex, 2);
      expect(controller.visibleLines.first, '第一段');
    });

    test('persists settings changes and syncs window presentation', () async {
      final store = MemoryReaderPreferencesStore();
      final windowController = FakePlatformWindowController();
      final controller = ReaderController(
        initialContent: 'One\nTwo\nThree',
        preferencesStore: store,
        windowController: windowController,
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.toggleOneLineMode();
      controller.setModeToggleTrigger(ReaderModeToggleTrigger.middleClick);
      controller.setLanguageMode(ReaderLanguageMode.english);
      controller.setAppDisguisePreset(ReaderAppDisguisePreset.terminal);
      controller.setCustomAppDisplayName('Work Terminal');
      controller.setFontFamilyPreset(ReaderFontFamilyPreset.monospace);
      controller.setReadingAnimationEnabled(true);
      controller.setCustomFont(
        path: '/tmp/fonts/demo.ttf',
        displayName: 'demo.ttf',
      );
      controller.setFontScale(1.2);
      controller.setLineSpacing(1.8);
      controller.setReadingWidthFactor(0.7);
      controller.setWindowOpacity(0.78);
      controller.setAlwaysOnTop(true);
      controller.setHideTaskbarIcon(true);
      controller.setTransparentModeEnabled(true);
      controller.setTransparentTextShadowEnabled(false);
      controller.setPreferPunctuationLineBreaks(false);
      controller.setTextBrightnessFactor(0.6);
      controller.setTextColorMode(ReaderTextColorMode.custom);
      controller.setCustomTextColorValue(0xFF2B6CB0);
      final conflictMessage = controller.setShortcutBinding(
        ReaderShortcutAction.bossKey,
        ReaderShortcutKey.keyB,
      );
      await Future<void>.delayed(Duration.zero);

      final saved = await store.loadSnapshot();
      expect(saved.settings.oneLineMode, isTrue);
      expect(
        saved.settings.modeToggleTrigger,
        ReaderModeToggleTrigger.middleClick,
      );
      expect(saved.settings.languageMode, ReaderLanguageMode.english);
      expect(
        saved.settings.appDisguisePreset,
        ReaderAppDisguisePreset.terminal,
      );
      expect(saved.settings.customAppDisplayName, 'Work Terminal');
      expect(saved.settings.effectiveAppDisplayName, 'Work Terminal');
      expect(saved.settings.fontFamilyPreset, ReaderFontFamilyPreset.custom);
      expect(saved.settings.readingAnimationEnabled, isTrue);
      expect(saved.settings.customFontPath, '/tmp/fonts/demo.ttf');
      expect(saved.settings.customFontDisplayName, 'demo.ttf');
      expect(saved.settings.fontScale, 1.2);
      expect(saved.settings.lineSpacing, 1.8);
      expect(saved.settings.readingWidthFactor, 0.7);
      expect(saved.settings.windowOpacity, 0.78);
      expect(saved.settings.alwaysOnTop, isTrue);
      expect(saved.settings.hideTaskbarIcon, isTrue);
      expect(saved.settings.transparentModeEnabled, isTrue);
      expect(saved.settings.transparentTextShadowEnabled, isFalse);
      expect(saved.settings.preferPunctuationLineBreaks, isFalse);
      expect(saved.settings.textBrightnessFactor, 0.6);
      expect(saved.settings.textColorMode, ReaderTextColorMode.custom);
      expect(saved.settings.customTextColorValue, 0xFF2B6CB0);
      expect(conflictMessage, isNull);
      expect(windowController.syncedSettings?.oneLineMode, isTrue);
      expect(
        windowController.syncedSettings?.modeToggleTrigger,
        ReaderModeToggleTrigger.middleClick,
      );
      expect(
        windowController.syncedSettings?.languageMode,
        ReaderLanguageMode.english,
      );
      expect(
        windowController.syncedSettings?.appDisguisePreset,
        ReaderAppDisguisePreset.terminal,
      );
      expect(
        windowController.syncedSettings?.customAppDisplayName,
        'Work Terminal',
      );
      expect(
        windowController.syncedSettings?.fontFamilyPreset,
        ReaderFontFamilyPreset.custom,
      );
      expect(windowController.syncedSettings?.readingAnimationEnabled, isTrue);
      expect(
        windowController.syncedSettings?.customFontPath,
        '/tmp/fonts/demo.ttf',
      );
      expect(
        windowController.syncedSettings?.customFontDisplayName,
        'demo.ttf',
      );
      expect(windowController.syncedSettings?.fontScale, 1.2);
      expect(windowController.syncedSettings?.lineSpacing, 1.8);
      expect(windowController.syncedSettings?.readingWidthFactor, 0.7);
      expect(windowController.syncedSettings?.windowOpacity, 0.78);
      expect(windowController.syncedSettings?.alwaysOnTop, isTrue);
      expect(windowController.syncedSettings?.hideTaskbarIcon, isTrue);
      expect(windowController.syncedSettings?.transparentModeEnabled, isTrue);
      expect(
        windowController.syncedSettings?.transparentTextShadowEnabled,
        isFalse,
      );
      expect(
        windowController.syncedSettings?.preferPunctuationLineBreaks,
        isFalse,
      );
      expect(windowController.syncedSettings?.textBrightnessFactor, 0.6);
      expect(
        windowController.syncedSettings?.textColorMode,
        ReaderTextColorMode.custom,
      );
      expect(windowController.syncedSettings?.customTextColorValue, 0xFF2B6CB0);
    });

    test('clamps font scale to the supported 50 percent minimum', () async {
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.setFontScale(0.4);

      expect(controller.settings.fontScale, ReaderSettings.minFontScale);
    });

    test('clamps numeric reader settings to supported ranges', () async {
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.setLineSpacing(99);
      controller.setReadingWidthFactor(-1);
      controller.setWindowOpacity(double.nan);

      expect(controller.settings.lineSpacing, ReaderSettings.maxLineSpacing);
      expect(
        controller.settings.readingWidthFactor,
        ReaderSettings.minReadingWidthFactor,
      );
      expect(
        controller.settings.windowOpacity,
        ReaderSettings.defaults.windowOpacity,
      );
    });

    test('auto page settings persist and clamp the interval', () async {
      final store = MemoryReaderPreferencesStore();
      final controller = ReaderController(
        initialContent: 'One\nTwo\nThree',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();

      expect(controller.settings.autoPageEnabled, isFalse);
      expect(
        controller.settings.autoPageIntervalSeconds,
        ReaderSettings.defaultAutoPageIntervalSeconds,
      );
      expect(
        controller.settings.autoPageGranularity,
        ReaderAutoPageGranularity.page,
      );

      controller.setAutoPageEnabled(true);
      controller.setAutoPageIntervalSeconds(99);
      controller.setAutoPageGranularity(ReaderAutoPageGranularity.line);
      await Future<void>.delayed(Duration.zero);

      expect(controller.settings.autoPageEnabled, isTrue);
      expect(
        controller.settings.autoPageIntervalSeconds,
        ReaderSettings.maxAutoPageIntervalSeconds,
      );
      expect(
        controller.settings.autoPageGranularity,
        ReaderAutoPageGranularity.line,
      );

      controller.setAutoPageIntervalSeconds(0);
      expect(
        controller.settings.autoPageIntervalSeconds,
        ReaderSettings.minAutoPageIntervalSeconds,
      );

      expect(
        controller.settings.pageOverlapLineCount,
        ReaderSettings.defaultPageOverlapLineCount,
      );
      controller.setPageOverlapLineCount(99);
      expect(
        controller.settings.pageOverlapLineCount,
        ReaderSettings.maxPageOverlapLineCount,
      );
      controller.setPageOverlapLineCount(-3);
      expect(
        controller.settings.pageOverlapLineCount,
        ReaderSettings.minPageOverlapLineCount,
      );
      await Future<void>.delayed(Duration.zero);

      final saved = await store.loadSnapshot();
      expect(
        saved.settings.pageOverlapLineCount,
        ReaderSettings.minPageOverlapLineCount,
      );
      expect(saved.settings.autoPageEnabled, isTrue);
      expect(
        saved.settings.autoPageIntervalSeconds,
        ReaderSettings.minAutoPageIntervalSeconds,
      );
      expect(
        saved.settings.autoPageGranularity,
        ReaderAutoPageGranularity.line,
      );
    });

    test('preset app display names remain preset-managed', () async {
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.setAppDisguisePreset(ReaderAppDisguisePreset.terminal);
      controller.setCustomAppDisplayName('Terminal');

      expect(controller.settings.customAppDisplayName, isNull);
      expect(controller.settings.effectiveAppDisplayName, 'Terminal');

      controller.setAppDisguisePreset(ReaderAppDisguisePreset.notes);

      expect(controller.settings.customAppDisplayName, isNull);
      expect(controller.settings.effectiveAppDisplayName, 'Notes');
    });

    test('rejects conflicting shortcut assignments', () async {
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();

      final message = controller.setShortcutBinding(
        ReaderShortcutAction.bossKey,
        ReaderShortcutKey.arrowDown,
      );

      expect(message, isNotNull);
      expect(
        controller.settings.shortcutBindings.bossKey,
        ReaderShortcutBindings.defaults.bossKey,
      );
    });

    test('migrates the legacy bare B boss key to a safe global shortcut', () {
      final bindings = ReaderShortcutBindings.fromJson(const {
        'bossKey': 'keyB',
      });

      expect(bindings.bossKey, ReaderShortcutKey.controlShiftB);
    });

    test('clearing a custom font falls back to the system preset', () async {
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(
          initialSettings: ReaderSettings.defaults.copyWith(
            fontFamilyPreset: ReaderFontFamilyPreset.custom,
            customFontPath: '/tmp/fonts/demo.ttf',
            customFontDisplayName: 'demo.ttf',
          ),
        ),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      controller.clearCustomFont();

      expect(
        controller.settings.fontFamilyPreset,
        ReaderFontFamilyPreset.system,
      );
      expect(controller.settings.customFontPath, isNull);
      expect(controller.settings.customFontDisplayName, isNull);
    });

    test(
      'entering custom text color mode seeds from the adaptive color',
      () async {
        final controller = ReaderController(
          initialContent: 'One\nTwo',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(),
          libraryStorage: MemoryReaderLibraryStorage(),
        );

        await controller.initialize();
        controller.setTextBrightnessFactor(0.5);
        controller.setTextColorMode(ReaderTextColorMode.custom);

        expect(controller.settings.textColorMode, ReaderTextColorMode.custom);
        expect(
          controller.settings.customTextColorValue,
          _dimmedColorValue(ReaderSettings.defaultCustomTextColorValue, 0.5),
        );
      },
    );

    test(
      'boss key toggles hide and restore through window controller',
      () async {
        final windowController = FakePlatformWindowController();
        final controller = ReaderController(
          initialContent: 'One\nTwo',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: windowController,
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(),
          libraryStorage: MemoryReaderLibraryStorage(),
        );

        await controller.initialize();
        expect(controller.shouldShowTrayIcon, isFalse);
        await controller.toggleBossKey();
        expect(controller.isBossKeyHidden, isTrue);
        expect(controller.shouldShowTrayIcon, isTrue);
        expect(windowController.hideForBossKeyCount, 1);

        await controller.toggleBossKey();
        expect(controller.isBossKeyHidden, isFalse);
        expect(controller.shouldShowTrayIcon, isFalse);
        expect(windowController.restoreFromBossKeyCount, 1);
      },
    );

    test('locates reader through window controller', () async {
      final windowController = FakePlatformWindowController();
      final controller = ReaderController(
        initialContent: 'One\nTwo',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: windowController,
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      await controller.toggleBossKey();
      await controller.showFromTray();
      expect(controller.isBossKeyHidden, isFalse);
      expect(windowController.restoreFromBossKeyCount, 1);
      expect(windowController.locateReaderCount, 0);
      await controller.locateReader();

      expect(windowController.locateReaderCount, 1);
      expect(windowController.syncedSettings, controller.settings);
    });

    test('restores saved progress for imported txt files', () async {
      final store = MemoryReaderPreferencesStore(
        initialBookshelf: [
          ReaderBookRecord(
            path: '/tmp/story.txt',
            displayName: 'story.txt',
            lastOpenedAt: DateTime(2026, 3, 13),
            lastReadLineIndex: 2,
            burnedLineCount: 0,
            burnModeEnabled: false,
            fileBookmark: 'bookmark:/tmp/story.txt',
          ),
        ],
      );
      final controller = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(
          resolvedPaths: {
            'bookmark:/tmp/story.txt': const ResolvedReaderFileBookmark(
              path: '/tmp/story.txt',
            ),
          },
        ),
        importService: FakeReaderImportService(
          files: {'/tmp/story.txt': '一\n二\n三\n四\n五'},
        ),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();

      expect(controller.currentDisplayName, 'story.txt');
      expect(controller.visibleLines.first, '三');
    });

    test('opening a book clears legacy burn mode state', () async {
      final store = MemoryReaderPreferencesStore();
      final controller = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: FakeReaderImportService(
          files: {'/tmp/web.txt': '甲\n乙\n丙\n丁'},
        ),
        libraryStorage: MemoryReaderLibraryStorage(),
      );

      await controller.initialize();
      await controller.importFromPath('/tmp/web.txt');
      await Future<void>.delayed(Duration.zero);

      expect(controller.burnModeEnabled, isFalse);
      expect(controller.visibleLines.first, '甲');

      final snapshot = await store.loadSnapshot();
      final savedBook = snapshot.bookshelf.single;
      expect(savedBook.burnModeEnabled, isFalse);
      expect(savedBook.burnedLineCount, 0);
    });

    test(
      'successful re-import clears stale state and restores content',
      () async {
        final files = <String, String>{};
        final controller = ReaderController(
          initialContent: 'fallback',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(files: files),
          libraryStorage: MemoryReaderLibraryStorage(),
        );

        await controller.initialize();

        final firstMessage = await controller.importFromPath('/tmp/retry.txt');
        expect(firstMessage, isNotNull);
        expect(controller.isBookStale('/tmp/retry.txt'), isTrue);

        files['/tmp/retry.txt'] = '重新导入成功';
        final retryMessage = await controller.importFromPath('/tmp/retry.txt');

        expect(retryMessage, isNull);
        expect(controller.isBookStale('/tmp/retry.txt'), isFalse);
        expect(controller.currentDisplayName, 'retry.txt');
        expect(controller.visibleLines.first, '重新导入成功');
      },
    );

    test('restores from managed copy after app restart', () async {
      final files = <String, String>{'/tmp/persist.txt': '第一版\n第二行'};
      final libraryStorage = MemoryReaderLibraryStorage();
      final importService = FakeReaderImportService(
        files: files,
        managedFiles: libraryStorage.files,
      );
      final store = MemoryReaderPreferencesStore();

      final firstController = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importService,
        libraryStorage: libraryStorage,
      );
      await firstController.initialize();
      await firstController.importFromPath('/tmp/persist.txt');

      files.clear();

      final secondController = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importService,
        libraryStorage: libraryStorage,
      );
      await secondController.initialize();

      expect(secondController.currentDisplayName, 'persist.txt');
      expect(secondController.visibleLines.first, '第一版');
    });

    test(
      'reports managed-copy write failures without replacing active content',
      () async {
        final storage = _FailingReaderLibraryStorage();
        final importer = FakeReaderImportService(
          files: {'/book.txt': '第一行\n第二行'},
        );
        final controller = ReaderController(
          initialContent: 'fallback',
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: importer,
          libraryStorage: storage,
        );
        await controller.initialize();
        storage.fail = true;

        final message = await controller.importFromPath('/book.txt');

        expect(message, isNotNull);
        expect(controller.hasImportedBook, isFalse);
        expect(controller.visibleText, 'fallback');
      },
    );

    test('reopening a managed copy does not rewrite it', () async {
      final storage = _FailingReaderLibraryStorage();
      final importer = FakeReaderImportService(
        files: {'/book.txt': '第一行\n第二行'},
        managedFiles: storage.files,
      );
      final controller = ReaderController(
        initialContent: 'fallback',
        preferencesStore: MemoryReaderPreferencesStore(),
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importer,
        libraryStorage: storage,
      );
      await controller.initialize();
      await controller.importFromPath('/book.txt');
      final writesAfterImport = storage.writeCount;

      await controller.openBookshelfEntry('/book.txt');

      expect(storage.writeCount, writesAfterImport);
    });

    test('progress saves merge books added by another instance', () async {
      final store = MemoryReaderPreferencesStore();
      final storage = MemoryReaderLibraryStorage();
      final importer = FakeReaderImportService(
        files: {'/old.txt': '旧书\n第二行', '/new.txt': '新书'},
        managedFiles: storage.files,
      );
      final first = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importer,
        libraryStorage: storage,
      );
      final second = ReaderController(
        initialContent: 'fallback',
        preferencesStore: store,
        windowController: FakePlatformWindowController(),
        fileBookmarkService: FakeReaderFileBookmarkService(),
        importService: importer,
        libraryStorage: storage,
      );
      await first.initialize();
      await first.importFromPath('/old.txt');
      await second.initialize();
      await second.importFromPath('/new.txt');
      first.nextLine();
      await Future<void>.delayed(Duration.zero);

      final snapshot = await store.loadSnapshot();
      expect(
        snapshot.bookshelf.map((book) => book.path),
        containsAll(['/old.txt', '/new.txt']),
      );
      expect(
        snapshot.bookshelf
            .firstWhere((book) => book.path == '/old.txt')
            .lastReadLineIndex,
        1,
      );
    });
  });

  group('SharedPreferencesReaderPreferencesStore', () {
    test(
      'uses default non-topmost when always-on-top preference is missing',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final store = await SharedPreferencesReaderPreferencesStore.create();

        final loaded = await store.loadSnapshot();

        expect(loaded.settings.alwaysOnTop, isFalse);
      },
    );

    test('keeps saved always-on-top value for existing users', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reader.alwaysOnTop': true,
      });
      final store = await SharedPreferencesReaderPreferencesStore.create();

      final loaded = await store.loadSnapshot();

      expect(loaded.settings.alwaysOnTop, isTrue);
    });

    test('falls back from corrupted saved preferences', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reader.modeToggleTrigger': 'bad-trigger',
        'reader.languageMode': 'bad-language',
        'reader.fontFamilyPreset': 'bad-font',
        'reader.textColorMode': 'bad-color-mode',
        'reader.fontScale': double.nan,
        'reader.lineSpacing': 99.0,
        'reader.readingWidthFactor': -1.0,
        'reader.windowOpacity': double.nan,
        'reader.shortcutBindings': '{bad-json',
        'reader.bookshelf': '{bad-json',
      });
      final store = await SharedPreferencesReaderPreferencesStore.create();

      final loaded = await store.loadSnapshot();

      expect(
        loaded.settings.modeToggleTrigger,
        ReaderSettings.defaults.modeToggleTrigger,
      );
      expect(
        loaded.settings.languageMode,
        ReaderSettings.defaults.languageMode,
      );
      expect(
        loaded.settings.fontFamilyPreset,
        ReaderSettings.defaults.fontFamilyPreset,
      );
      expect(
        loaded.settings.textColorMode,
        ReaderSettings.defaults.textColorMode,
      );
      expect(loaded.settings.fontScale, ReaderSettings.defaults.fontScale);
      expect(loaded.settings.lineSpacing, ReaderSettings.maxLineSpacing);
      expect(
        loaded.settings.readingWidthFactor,
        ReaderSettings.minReadingWidthFactor,
      );
      expect(
        loaded.settings.windowOpacity,
        ReaderSettings.defaults.windowOpacity,
      );
      expect(loaded.settings.hideTaskbarIcon, isFalse);
      expect(loaded.settings.locatorHighlightEnabled, isTrue);
      expect(loaded.settings.shortcutBindings, ReaderShortcutBindings.defaults);
      expect(loaded.bookshelf, isEmpty);
    });

    test('loads previously saved values', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = await SharedPreferencesReaderPreferencesStore.create();
      const settings = ReaderSettings(
        oneLineMode: true,
        modeToggleTrigger: ReaderModeToggleTrigger.keyboardShortcut,
        languageMode: ReaderLanguageMode.english,
        appDisguisePreset: ReaderAppDisguisePreset.devStudio,
        customAppDisplayName: 'Research IDE',
        alwaysOnTop: false,
        hideTaskbarIcon: true,
        locatorHighlightEnabled: false,
        readingAnimationEnabled: true,
        preferPunctuationLineBreaks: false,
        fontScale: 1.2,
        lineSpacing: 1.8,
        readingWidthFactor: 0.72,
        windowOpacity: 0.78,
        fontFamilyPreset: ReaderFontFamilyPreset.serif,
        customFontPath: '/tmp/fonts/book.ttf',
        customFontDisplayName: 'book.ttf',
        transparentModeEnabled: true,
        transparentTextShadowEnabled: false,
        textColorMode: ReaderTextColorMode.custom,
        customTextColorValue: 0xFF0F766E,
        textBrightnessFactor: 0.6,
        shortcutBindings: ReaderShortcutBindings.defaults,
        autoPageEnabled: true,
        autoPageIntervalSeconds: 12,
        autoPageGranularity: ReaderAutoPageGranularity.line,
        pageOverlapLineCount: 3,
      );

      await store.saveSettings(settings);
      await store.saveBookshelf([
        ReaderBookRecord(
          path: '/tmp/book.txt',
          displayName: 'book.txt',
          lastOpenedAt: DateTime(2026, 3, 13),
          lastReadLineIndex: 3,
          burnedLineCount: 1,
          burnModeEnabled: false,
          fileBookmark: 'bookmark:/tmp/book.txt',
        ),
      ]);
      final loaded = await store.loadSnapshot();

      expect(loaded.settings.oneLineMode, isTrue);
      expect(
        loaded.settings.modeToggleTrigger,
        ReaderModeToggleTrigger.keyboardShortcut,
      );
      expect(
        loaded.settings.appDisguisePreset,
        ReaderAppDisguisePreset.devStudio,
      );
      expect(loaded.settings.customAppDisplayName, 'Research IDE');
      expect(loaded.settings.alwaysOnTop, isFalse);
      expect(loaded.settings.hideTaskbarIcon, isTrue);
      expect(loaded.settings.locatorHighlightEnabled, isFalse);
      expect(loaded.settings.preferPunctuationLineBreaks, isFalse);
      expect(loaded.settings.fontScale, 1.2);
      expect(loaded.settings.lineSpacing, 1.8);
      expect(loaded.settings.readingWidthFactor, 0.72);
      expect(loaded.settings.windowOpacity, 0.78);
      expect(loaded.settings.fontFamilyPreset, ReaderFontFamilyPreset.serif);
      expect(loaded.settings.customFontPath, '/tmp/fonts/book.ttf');
      expect(loaded.settings.customFontDisplayName, 'book.ttf');
      expect(loaded.settings.transparentModeEnabled, isTrue);
      expect(loaded.settings.transparentTextShadowEnabled, isFalse);
      expect(loaded.settings.textBrightnessFactor, 0.6);
      expect(loaded.settings.textColorMode, ReaderTextColorMode.custom);
      expect(loaded.settings.customTextColorValue, 0xFF0F766E);
      expect(loaded.settings.autoPageEnabled, isTrue);
      expect(loaded.settings.autoPageIntervalSeconds, 12);
      expect(
        loaded.settings.autoPageGranularity,
        ReaderAutoPageGranularity.line,
      );
      expect(loaded.settings.pageOverlapLineCount, 3);
      expect(loaded.bookshelf.single.path, '/tmp/book.txt');
      expect(loaded.bookshelf.single.burnModeEnabled, isFalse);
      expect(loaded.bookshelf.single.fileBookmark, 'bookmark:/tmp/book.txt');
    });
    test(
      'searchMatchingLines supports unbounded full-book search and tracks content revision',
      () async {
        final content = List<String>.generate(
          35,
          (index) => 'Match line $index',
        ).join('\n');
        final controller = ReaderController(
          initialContent: content,
          preferencesStore: MemoryReaderPreferencesStore(),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(
            files: {'/tmp/book.mobi': 'Another match line'},
          ),
          libraryStorage: MemoryReaderLibraryStorage(),
        );

        expect(controller.searchMatchingLines('match').length, 20);
        final allMatches = controller.searchMatchingLines('match', limit: null);
        expect(allMatches.length, 35);
        expect(allMatches.first, 0);
        expect(allMatches.last, 34);

        final initialRevision = controller.contentRevision;
        final error = await controller.importFromPath('/tmp/book.mobi');
        expect(error, isNull);
        expect(controller.contentRevision, greaterThan(initialRevision));
        expect(controller.searchMatchingLines('match', limit: null), [0]);
      },
    );

    test(
      'importFromPath surfaces localized DRM error from typed import exception',
      () async {
        final controller = ReaderController(
          initialContent: 'Demo',
          preferencesStore: MemoryReaderPreferencesStore(
            initialSettings: ReaderSettings.defaults.copyWith(
              languageMode: ReaderLanguageMode.english,
            ),
          ),
          windowController: FakePlatformWindowController(),
          fileBookmarkService: FakeReaderFileBookmarkService(),
          importService: FakeReaderImportService(
            errors: {
              '/tmp/locked.mobi': const ReaderImportException(
                ReaderImportErrorCode.drmProtected,
              ),
            },
          ),
          libraryStorage: MemoryReaderLibraryStorage(),
        );
        await controller.initialize();

        final message = await controller.importFromPath('/tmp/locked.mobi');
        expect(message, 'DRM-protected ebooks are not supported');
      },
    );
  });
}

int _dimmedColorValue(int colorValue, double factor) {
  final hsl = HSLColor.fromColor(Color(colorValue));
  return hsl
      .withLightness((hsl.lightness * factor).clamp(0.0, 1.0))
      .toColor()
      .toARGB32();
}

class FakeReaderFileBookmarkService implements ReaderFileBookmarkService {
  FakeReaderFileBookmarkService({
    Map<String, String>? createdBookmarks,
    Map<String, ResolvedReaderFileBookmark>? resolvedPaths,
  }) : createdBookmarks = createdBookmarks ?? const <String, String>{},
       resolvedPaths =
           resolvedPaths ?? const <String, ResolvedReaderFileBookmark>{};

  final Map<String, String> createdBookmarks;
  final Map<String, ResolvedReaderFileBookmark> resolvedPaths;

  @override
  Future<String?> createBookmark(String filePath) async {
    return createdBookmarks[filePath] ?? 'bookmark:$filePath';
  }

  @override
  Future<ResolvedReaderFileBookmark?> resolveBookmark(String bookmark) async {
    return resolvedPaths[bookmark] ??
        ResolvedReaderFileBookmark(
          path: bookmark.replaceFirst('bookmark:', ''),
        );
  }
}

class FakeReaderImportService implements ReaderImportService {
  FakeReaderImportService({
    Map<String, String>? files,
    Map<String, String>? managedFiles,
    Map<String, Object>? errors,
    this.pickedPath,
  }) : files = files ?? const <String, String>{},
       managedFiles = managedFiles ?? const <String, String>{},
       errors = errors ?? const <String, Object>{};

  final Map<String, String> files;
  final Map<String, String> managedFiles;
  final Map<String, Object> errors;
  final String? pickedPath;

  @override
  bool isSupportedTextFilePath(String filePath) {
    final normalized = filePath.toLowerCase();
    return normalized.endsWith('.txt') ||
        normalized.endsWith('.epub') ||
        normalized.endsWith('.mobi') ||
        normalized.endsWith('.prc') ||
        normalized.endsWith('.azw') ||
        normalized.endsWith('.html') ||
        normalized.endsWith('.htm') ||
        normalized.endsWith('.md') ||
        normalized.endsWith('.markdown') ||
        normalized.endsWith('.fb2') ||
        normalized.endsWith('.docx') ||
        normalized.endsWith('.pdf');
  }

  @override
  Future<ImportedTextFile> openTxtFile(String filePath) async {
    final error = errors[filePath];
    if (error != null) {
      throw error;
    }
    final content = files[filePath] ?? managedFiles[filePath];
    if (content == null) {
      throw Exception('missing file');
    }

    return ImportedTextFile(
      path: filePath,
      displayName: filePath.split('/').last,
      content: content,
    );
  }

  @override
  Future<ImportedTextFile?> pickTxtFile() async {
    if (pickedPath == null) {
      return null;
    }

    return openTxtFile(pickedPath!);
  }
}

class FakePlatformWindowController implements PlatformWindowController {
  ReaderSettings? syncedSettings;
  int hideForBossKeyCount = 0;
  int restoreFromBossKeyCount = 0;
  int locateReaderCount = 0;

  @override
  bool get supportsFloatingControls => true;

  @override
  bool get supportsFramelessWindow => true;

  @override
  bool get supportsManualResize => true;

  @override
  bool get supportsBossKey => true;

  @override
  bool get supportsTaskbarIconVisibility => true;

  @override
  bool get supportsTrayIcon => false;

  @override
  Future<void> initialize({ReaderSettings? settings}) async {}

  @override
  Future<void> prepareForControlPanel({required Size screenSize}) async {}

  @override
  Future<void> restoreAfterControlPanel(ReaderSettings settings) async {
    syncedSettings = settings;
  }

  @override
  Future<void> startDragging() async {}

  @override
  Future<void> resizeWindow(WindowResizeEdge edge, Offset delta) async {}

  @override
  Future<void> hideForBossKey(ReaderSettings settings) async {
    hideForBossKeyCount += 1;
  }

  @override
  Future<void> restoreFromBossKey(ReaderSettings settings) async {
    restoreFromBossKeyCount += 1;
  }

  @override
  Future<void> syncPresentation(ReaderSettings settings) async {
    syncedSettings = settings;
  }

  @override
  Future<void> bringToForegroundFromSystemActivation() async {}

  @override
  Future<void> locateReader(ReaderSettings settings) async {
    locateReaderCount += 1;
    syncedSettings = settings;
  }

  @override
  Future<void> closeWindow() async {}
}

class _FailingPreferencesStore extends MemoryReaderPreferencesStore {
  bool failSettings = false;
  bool failBooks = false;

  @override
  Future<void> saveSettings(ReaderSettings settings) async {
    if (failSettings) throw const FileSystemException('Settings unavailable');
    await super.saveSettings(settings);
  }

  @override
  Future<void> saveBookshelf(List<ReaderBookRecord> bookshelf) async {
    if (failBooks) throw const FileSystemException('Bookshelf unavailable');
    await super.saveBookshelf(bookshelf);
  }
}

class _FailingReaderLibraryStorage extends MemoryReaderLibraryStorage {
  bool fail = false;
  int writeCount = 0;

  @override
  Future<StoredReaderFile> saveImportedFile(
    ImportedTextFile file, {
    String? existingStoredPath,
  }) async {
    writeCount += 1;
    if (fail) {
      throw const FileSystemException('disk full');
    }
    return super.saveImportedFile(file, existingStoredPath: existingStoredPath);
  }
}
