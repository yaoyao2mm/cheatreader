import 'package:flutter/widgets.dart';

import 'src/platform_window_controller.dart';
import 'src/platform_startup_behavior.dart';
import 'src/reader_app.dart';
import 'src/reader_bookshelf_storage.dart';
import 'src/reader_controller.dart';
import 'src/reader_custom_font.dart';
import 'src/reader_file_bookmark_service.dart';
import 'src/reader_import_service.dart';
import 'src/reader_json_storage.dart';
import 'src/reader_launch_options.dart';
import 'src/reader_library_storage.dart';
import 'src/reader_localization.dart';
import 'src/reader_preferences.dart';
import 'src/reader_settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  final preferencesStore = await _createPreferencesStore();
  final launchOptions = ReaderLaunchOptions.fromArgs(args);
  final storedSnapshot = await preferencesStore.loadSnapshot();
  final snapshot = applyLaunchOptionsToSnapshot(
    storedSnapshot,
    launchOptions,
    forceMultiLineStartup: shouldForceMultiLineStartup(),
  );
  if (snapshot.settings.customFontPath case final customFontPath?) {
    await ensureReaderCustomFontLoaded(customFontPath);
  }
  if (!preferencesStore.hasStorageFailure &&
      !_settingsMatch(storedSnapshot.settings, snapshot.settings)) {
    try {
      await preferencesStore.saveSettings(snapshot.settings);
    } catch (_) {
      // Launch options still apply to the current session.
    }
  }
  final launchLocalizations = stringsForSettings(snapshot.settings);
  final windowController = createPlatformWindowController();
  final fileBookmarkService = PlatformReaderFileBookmarkService();
  final importService = FileSelectorReaderImportService();
  final libraryStorage = PlatformReaderLibraryStorage();
  try {
    await windowController.initialize(settings: snapshot.settings);
  } catch (_) {
    // Fall back to the default behavior if window initialization fails.
  }

  final controller = ReaderController(
    initialContent: launchLocalizations.demoContent,
    preferencesStore: preferencesStore,
    windowController: windowController,
    fileBookmarkService: fileBookmarkService,
    importService: importService,
    libraryStorage: libraryStorage,
  );
  try {
    await controller.initialize(snapshot: snapshot);
  } catch (_) {
    // Preserve startup on platforms where a desktop plugin may fail.
  }

  runApp(
    CheatReaderApp(controller: controller, windowController: windowController),
  );
}

Future<ReaderPreferencesStore> _createPreferencesStore() async {
  try {
    return await SharedPreferencesReaderPreferencesStore.create(
      settingsStorage: ReaderJsonStorage<Map<String, dynamic>>(
        resolveDirectory: PlatformReaderLibraryStorage().resolveBaseDirectory,
        fileName: 'settings.json',
        decode: (value) {
          if (value is! Map<String, dynamic>) {
            throw const FormatException('Invalid reader settings');
          }
          return value;
        },
        encode: (value) => value,
      ),
      bookshelfStorage: ReaderBookshelfStorage(
        PlatformReaderLibraryStorage().resolveBaseDirectory,
      ),
    );
  } catch (_) {
    return MemoryReaderPreferencesStore(hasStorageFailure: true);
  }
}

bool _settingsMatch(ReaderSettings a, ReaderSettings b) {
  return a.oneLineMode == b.oneLineMode &&
      a.modeToggleTrigger == b.modeToggleTrigger &&
      a.languageMode == b.languageMode &&
      a.appDisguisePreset == b.appDisguisePreset &&
      a.customAppDisplayName == b.customAppDisplayName &&
      a.alwaysOnTop == b.alwaysOnTop &&
      a.hideTaskbarIcon == b.hideTaskbarIcon &&
      a.locatorHighlightEnabled == b.locatorHighlightEnabled &&
      a.readingAnimationEnabled == b.readingAnimationEnabled &&
      a.readerBackground == b.readerBackground &&
      a.lightSettingsPanel == b.lightSettingsPanel &&
      a.preferPunctuationLineBreaks == b.preferPunctuationLineBreaks &&
      a.fontScale == b.fontScale &&
      a.lineSpacing == b.lineSpacing &&
      a.readingWidthFactor == b.readingWidthFactor &&
      a.windowOpacity == b.windowOpacity &&
      a.fontFamilyPreset == b.fontFamilyPreset &&
      a.customFontPath == b.customFontPath &&
      a.customFontDisplayName == b.customFontDisplayName &&
      a.transparentModeEnabled == b.transparentModeEnabled &&
      a.transparentTextShadowEnabled == b.transparentTextShadowEnabled &&
      a.textColorMode == b.textColorMode &&
      a.customTextColorValue == b.customTextColorValue &&
      a.textBrightnessFactor == b.textBrightnessFactor &&
      a.shortcutBindings == b.shortcutBindings &&
      a.autoPageEnabled == b.autoPageEnabled &&
      a.autoPageIntervalSeconds == b.autoPageIntervalSeconds &&
      a.autoPageGranularity == b.autoPageGranularity &&
      a.pageOverlapLineCount == b.pageOverlapLineCount;
}
