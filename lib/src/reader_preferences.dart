import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'reader_book.dart';
import 'reader_bookshelf_storage.dart';
import 'reader_json_storage.dart';
import 'reader_settings.dart';
import 'reader_shortcuts.dart';

class ReaderPreferencesSnapshot {
  const ReaderPreferencesSnapshot({
    required this.settings,
    required this.bookshelf,
  });

  final ReaderSettings settings;
  final List<ReaderBookRecord> bookshelf;
}

abstract class ReaderPreferencesStore {
  bool get hasStorageFailure => false;

  Future<ReaderPreferencesSnapshot> loadSnapshot();

  Future<void> saveSettings(ReaderSettings settings);

  Future<void> saveBookshelf(List<ReaderBookRecord> bookshelf);

  Future<void> saveBook(
    ReaderBookRecord book, {
    bool onlyIfPresent = false,
  }) async {
    final books = (await loadSnapshot()).bookshelf;
    if (onlyIfPresent && !books.any((item) => item.path == book.path)) return;
    await saveBookshelf([
      ...books.where((item) => item.path != book.path),
      book,
    ]);
  }

  Future<void> removeBook(String path) async {
    final books = (await loadSnapshot()).bookshelf;
    await saveBookshelf(books.where((book) => book.path != path).toList());
  }
}

class SharedPreferencesReaderPreferencesStore extends ReaderPreferencesStore {
  SharedPreferencesReaderPreferencesStore(
    SharedPreferences preferences, {
    ReaderBookshelfStorage? bookshelfStorage,
  }) : _preferences = _ReaderPreferenceValues({
         for (final key in preferences.getKeys()) key: preferences.get(key),
       }),
       _sharedPreferences = preferences,
       _settingsStorage = null,
       _bookshelfStorage = bookshelfStorage;

  SharedPreferencesReaderPreferencesStore._(
    this._preferences,
    this._sharedPreferences,
    this._settingsStorage,
    this._bookshelfStorage,
  );

  final ReaderBookshelfStorage? _bookshelfStorage;
  final SharedPreferences? _sharedPreferences;
  final ReaderJsonStorage<Map<String, dynamic>>? _settingsStorage;
  Future<void> _settingsWriteQueue = Future<void>.value();

  static const _textSelectionEnabledKey = 'reader.textSelectionEnabled';
  static const _oneLineModeKey = 'reader.oneLineMode';
  static const _modeToggleTriggerKey = 'reader.modeToggleTrigger';
  static const _languageModeKey = 'reader.languageMode';
  static const _appDisguisePresetKey = 'reader.appDisguisePreset';
  static const _customAppDisplayNameKey = 'reader.customAppDisplayName';
  static const _alwaysOnTopKey = 'reader.alwaysOnTop';
  static const _hideTaskbarIconKey = 'reader.hideTaskbarIcon';
  static const _locatorHighlightEnabledKey = 'reader.locatorHighlightEnabled';
  static const _readingAnimationEnabledKey = 'reader.readingAnimationEnabled';
  static const _readerBackgroundKey = 'reader.background';
  static const _lightPanelKey = 'reader.lightSettingsPanel';
  static const _preferPunctuationLineBreaksKey =
      'reader.preferPunctuationLineBreaks';
  static const _fontScaleKey = 'reader.fontScale';
  static const _lineSpacingKey = 'reader.lineSpacing';
  static const _readingWidthFactorKey = 'reader.readingWidthFactor';
  static const _windowOpacityKey = 'reader.windowOpacity';
  static const _fontFamilyPresetKey = 'reader.fontFamilyPreset';
  static const _customFontPathKey = 'reader.customFontPath';
  static const _customFontDisplayNameKey = 'reader.customFontDisplayName';
  static const _transparentModeEnabledKey = 'reader.transparentModeEnabled';
  static const _transparentTextShadowEnabledKey =
      'reader.transparentTextShadowEnabled';
  static const _textColorModeKey = 'reader.textColorMode';
  static const _customTextColorValueKey = 'reader.customTextColorValue';
  static const _textBrightnessFactorKey = 'reader.textBrightnessFactor';
  static const _shortcutBindingsKey = 'reader.shortcutBindings';
  static const _autoPageEnabledKey = 'reader.autoPageEnabled';
  static const _autoPageIntervalSecondsKey = 'reader.autoPageIntervalSeconds';
  static const _autoPageGranularityKey = 'reader.autoPageGranularity';
  static const _pageOverlapLineCountKey = 'reader.pageOverlapLineCount';
  static const _bookshelfKey = 'reader.bookshelf';

  final _ReaderPreferenceValues _preferences;

  static Future<SharedPreferencesReaderPreferencesStore> create({
    ReaderBookshelfStorage? bookshelfStorage,
    ReaderJsonStorage<Map<String, dynamic>>? settingsStorage,
    Future<SharedPreferences> Function() loadLegacy =
        SharedPreferences.getInstance,
  }) async {
    SharedPreferences? preferences;
    try {
      preferences = await loadLegacy();
    } catch (_) {
      if (settingsStorage == null) rethrow;
    }
    final legacy = <String, dynamic>{
      if (preferences != null)
        for (final key in preferences.getKeys())
          if (key.startsWith('reader.')) key: preferences.get(key),
    };
    Map<String, dynamic>? values;
    var storageFailed = false;
    try {
      values = await settingsStorage?.transact(
        (stored) => stored ?? (preferences == null ? null : legacy),
      );
    } catch (_) {
      storageFailed = true;
    }
    final store = SharedPreferencesReaderPreferencesStore._(
      _ReaderPreferenceValues(values ?? legacy),
      preferences,
      settingsStorage,
      bookshelfStorage,
    );
    store._settingsStorageFailed =
        storageFailed || (values == null && preferences == null);
    store._legacyUnavailable = values == null && preferences == null;
    return store;
  }

  @override
  Future<ReaderPreferencesSnapshot> loadSnapshot() async {
    final legacyBooks = _loadBookshelf();
    var bookshelf = legacyBooks;
    try {
      if (_bookshelfStorage case final storage?) {
        if (_legacyUnavailable) {
          final storedBooks = await storage.readExisting();
          _bookshelfStorageFailed = storedBooks == null;
          bookshelf = storedBooks ?? legacyBooks;
        } else {
          bookshelf = await storage.load(legacyBooks);
          _bookshelfStorageFailed = false;
        }
      }
    } catch (_) {
      _bookshelfStorageFailed = true;
    }
    return ReaderPreferencesSnapshot(
      settings: ReaderSettings(
        readerBackground: _enumByName(
          ReaderBackground.values,
          _preferences.getString(_readerBackgroundKey),
          ReaderBackground.automatic,
        ),
        lightSettingsPanel: _preferences.getBool(_lightPanelKey) ?? false,
        textSelectionEnabled:
            _preferences.getBool(_textSelectionEnabledKey) ?? false,
        oneLineMode:
            _preferences.getBool(_oneLineModeKey) ??
            ReaderSettings.defaults.oneLineMode,
        modeToggleTrigger: _enumByName(
          ReaderModeToggleTrigger.values,
          _preferences.getString(_modeToggleTriggerKey),
          ReaderSettings.defaults.modeToggleTrigger,
        ),
        languageMode: _enumByName(
          ReaderLanguageMode.values,
          _preferences.getString(_languageModeKey),
          ReaderSettings.defaults.languageMode,
        ),
        appDisguisePreset: _enumByName(
          ReaderAppDisguisePreset.values,
          _preferences.getString(_appDisguisePresetKey),
          ReaderSettings.defaults.appDisguisePreset,
        ),
        customAppDisplayName: _preferences.getString(_customAppDisplayNameKey),
        alwaysOnTop:
            _preferences.getBool(_alwaysOnTopKey) ??
            ReaderSettings.defaults.alwaysOnTop,
        hideTaskbarIcon:
            _preferences.getBool(_hideTaskbarIconKey) ??
            ReaderSettings.defaults.hideTaskbarIcon,
        locatorHighlightEnabled:
            _preferences.getBool(_locatorHighlightEnabledKey) ??
            ReaderSettings.defaults.locatorHighlightEnabled,
        readingAnimationEnabled:
            _preferences.getBool(_readingAnimationEnabledKey) ??
            ReaderSettings.defaults.readingAnimationEnabled,
        preferPunctuationLineBreaks:
            _preferences.getBool(_preferPunctuationLineBreaksKey) ??
            ReaderSettings.defaults.preferPunctuationLineBreaks,
        fontScale: _normalizeFontScale(
          _preferences.getDouble(_fontScaleKey) ??
              ReaderSettings.defaults.fontScale,
        ),
        lineSpacing: _normalizeDoubleSetting(
          _preferences.getDouble(_lineSpacingKey) ??
              ReaderSettings.defaults.lineSpacing,
          min: ReaderSettings.minLineSpacing,
          max: ReaderSettings.maxLineSpacing,
          fallback: ReaderSettings.defaults.lineSpacing,
        ),
        readingWidthFactor: _normalizeDoubleSetting(
          _preferences.getDouble(_readingWidthFactorKey) ??
              ReaderSettings.defaults.readingWidthFactor,
          min: ReaderSettings.minReadingWidthFactor,
          max: ReaderSettings.maxReadingWidthFactor,
          fallback: ReaderSettings.defaults.readingWidthFactor,
        ),
        windowOpacity: _normalizeDoubleSetting(
          _preferences.getDouble(_windowOpacityKey) ??
              ReaderSettings.defaults.windowOpacity,
          min: ReaderSettings.minWindowOpacity,
          max: ReaderSettings.maxWindowOpacity,
          fallback: ReaderSettings.defaults.windowOpacity,
        ),
        fontFamilyPreset: _enumByName(
          ReaderFontFamilyPreset.values,
          _preferences.getString(_fontFamilyPresetKey),
          ReaderSettings.defaults.fontFamilyPreset,
        ),
        customFontPath: _preferences.getString(_customFontPathKey),
        customFontDisplayName: _preferences.getString(
          _customFontDisplayNameKey,
        ),
        transparentModeEnabled:
            _preferences.getBool(_transparentModeEnabledKey) ??
            ReaderSettings.defaults.transparentModeEnabled,
        transparentTextShadowEnabled:
            _preferences.getBool(_transparentTextShadowEnabledKey) ??
            ReaderSettings.defaults.transparentTextShadowEnabled,
        textColorMode: _enumByName(
          ReaderTextColorMode.values,
          _preferences.getString(_textColorModeKey),
          ReaderSettings.defaults.textColorMode,
        ),
        customTextColorValue: _normalizeOpaqueColorValue(
          _preferences.getInt(_customTextColorValueKey) ??
              ReaderSettings.defaults.customTextColorValue,
        ),
        textBrightnessFactor: _normalizeTextBrightnessFactor(
          _preferences.getDouble(_textBrightnessFactorKey) ??
              ReaderSettings.defaults.textBrightnessFactor,
        ),
        shortcutBindings: _loadShortcutBindings(),
        autoPageEnabled:
            _preferences.getBool(_autoPageEnabledKey) ??
            ReaderSettings.defaults.autoPageEnabled,
        autoPageIntervalSeconds: _normalizeAutoPageInterval(
          _preferences.getInt(_autoPageIntervalSecondsKey) ??
              ReaderSettings.defaults.autoPageIntervalSeconds,
        ),
        autoPageGranularity: _enumByName(
          ReaderAutoPageGranularity.values,
          _preferences.getString(_autoPageGranularityKey),
          ReaderSettings.defaults.autoPageGranularity,
        ),
        pageOverlapLineCount: _normalizePageOverlapLineCount(
          _preferences.getInt(_pageOverlapLineCountKey) ??
              ReaderSettings.defaults.pageOverlapLineCount,
        ),
      ),
      bookshelf: bookshelf,
    );
  }

  bool _settingsStorageFailed = false;
  bool _bookshelfStorageFailed = false;
  bool _legacyUnavailable = false;
  @override
  bool get hasStorageFailure =>
      _settingsStorageFailed || _bookshelfStorageFailed;

  @override
  Future<void> saveSettings(ReaderSettings settings) {
    final operation = _settingsWriteQueue.then((_) => _saveSettings(settings));
    _settingsWriteQueue = operation.catchError((_) {});
    return operation;
  }

  Future<void> _saveSettings(ReaderSettings settings) async {
    await _preferences.setBool(_oneLineModeKey, settings.oneLineMode);
    await _preferences.setString(
      _modeToggleTriggerKey,
      settings.modeToggleTrigger.name,
    );
    await _preferences.setString(_languageModeKey, settings.languageMode.name);
    await _preferences.setString(
      _appDisguisePresetKey,
      settings.appDisguisePreset.name,
    );
    if (settings.customAppDisplayName == null ||
        settings.customAppDisplayName!.trim().isEmpty) {
      await _preferences.remove(_customAppDisplayNameKey);
    } else {
      await _preferences.setString(
        _customAppDisplayNameKey,
        settings.customAppDisplayName!.trim(),
      );
    }
    await _preferences.setBool(
      _textSelectionEnabledKey,
      settings.textSelectionEnabled,
    );
    await _preferences.setBool(_alwaysOnTopKey, settings.alwaysOnTop);
    await _preferences.setString(
      _readerBackgroundKey,
      settings.readerBackground.name,
    );
    await _preferences.setBool(_lightPanelKey, settings.lightSettingsPanel);
    await _preferences.setBool(_hideTaskbarIconKey, settings.hideTaskbarIcon);
    await _preferences.setBool(
      _locatorHighlightEnabledKey,
      settings.locatorHighlightEnabled,
    );
    await _preferences.setBool(
      _readingAnimationEnabledKey,
      settings.readingAnimationEnabled,
    );
    await _preferences.setBool(
      _preferPunctuationLineBreaksKey,
      settings.preferPunctuationLineBreaks,
    );
    await _preferences.setDouble(
      _fontScaleKey,
      _normalizeFontScale(settings.fontScale),
    );
    await _preferences.setDouble(
      _lineSpacingKey,
      _normalizeDoubleSetting(
        settings.lineSpacing,
        min: ReaderSettings.minLineSpacing,
        max: ReaderSettings.maxLineSpacing,
        fallback: ReaderSettings.defaults.lineSpacing,
      ),
    );
    await _preferences.setDouble(
      _readingWidthFactorKey,
      _normalizeDoubleSetting(
        settings.readingWidthFactor,
        min: ReaderSettings.minReadingWidthFactor,
        max: ReaderSettings.maxReadingWidthFactor,
        fallback: ReaderSettings.defaults.readingWidthFactor,
      ),
    );
    await _preferences.setDouble(
      _windowOpacityKey,
      _normalizeDoubleSetting(
        settings.windowOpacity,
        min: ReaderSettings.minWindowOpacity,
        max: ReaderSettings.maxWindowOpacity,
        fallback: ReaderSettings.defaults.windowOpacity,
      ),
    );
    await _preferences.setString(
      _fontFamilyPresetKey,
      settings.fontFamilyPreset.name,
    );
    if (settings.customFontPath == null || settings.customFontPath!.isEmpty) {
      await _preferences.remove(_customFontPathKey);
    } else {
      await _preferences.setString(
        _customFontPathKey,
        settings.customFontPath!,
      );
    }
    if (settings.customFontDisplayName == null ||
        settings.customFontDisplayName!.isEmpty) {
      await _preferences.remove(_customFontDisplayNameKey);
    } else {
      await _preferences.setString(
        _customFontDisplayNameKey,
        settings.customFontDisplayName!,
      );
    }
    await _preferences.setBool(
      _transparentModeEnabledKey,
      settings.transparentModeEnabled,
    );
    await _preferences.setBool(
      _transparentTextShadowEnabledKey,
      settings.transparentTextShadowEnabled,
    );
    await _preferences.setString(
      _textColorModeKey,
      settings.textColorMode.name,
    );
    await _preferences.setInt(
      _customTextColorValueKey,
      _normalizeOpaqueColorValue(settings.customTextColorValue),
    );
    await _preferences.setDouble(
      _textBrightnessFactorKey,
      _normalizeTextBrightnessFactor(settings.textBrightnessFactor),
    );
    await _preferences.setString(
      _shortcutBindingsKey,
      jsonEncode(settings.shortcutBindings.toJson()),
    );
    await _preferences.setBool(_autoPageEnabledKey, settings.autoPageEnabled);
    await _preferences.setInt(
      _autoPageIntervalSecondsKey,
      _normalizeAutoPageInterval(settings.autoPageIntervalSeconds),
    );
    await _preferences.setString(
      _autoPageGranularityKey,
      settings.autoPageGranularity.name,
    );
    await _preferences.setInt(
      _pageOverlapLineCountKey,
      _normalizePageOverlapLineCount(settings.pageOverlapLineCount),
    );
    await _flush();
  }

  Future<void> _flush() async {
    if (_settingsStorage case final storage?) {
      try {
        await storage.transact(
          (_) => Map<String, dynamic>.from(_preferences.values),
        );
        _settingsStorageFailed = false;
      } catch (_) {
        _settingsStorageFailed = true;
        rethrow;
      }
      return;
    }
    final preferences = _sharedPreferences!;
    final removedKeys = preferences.getKeys().where(
      (key) =>
          key.startsWith('reader.') && !_preferences.values.containsKey(key),
    );
    for (final key in removedKeys.toList()) {
      if (!await preferences.remove(key)) {
        throw StateError('Could not save $key');
      }
    }
    for (final entry in _preferences.values.entries) {
      final saved = await switch (entry.value) {
        final bool value => preferences.setBool(entry.key, value),
        final int value => preferences.setInt(entry.key, value),
        final double value => preferences.setDouble(entry.key, value),
        final String value => preferences.setString(entry.key, value),
        _ => Future.value(true),
      };
      if (!saved) throw StateError('Could not save ${entry.key}');
    }
  }

  @override
  Future<void> saveBookshelf(List<ReaderBookRecord> bookshelf) async {
    if (_bookshelfStorage case final storage?) {
      await storage.update(_loadBookshelf(), replace: bookshelf);
      _bookshelfStorageFailed = false;
      return;
    }
    await _preferences.setString(
      _bookshelfKey,
      jsonEncode(bookshelf.map((book) => book.toJson()).toList()),
    );
    await _flush();
  }

  @override
  Future<void> saveBook(
    ReaderBookRecord book, {
    bool onlyIfPresent = false,
  }) async {
    if (_bookshelfStorage case final storage?) {
      await storage.update(
        _loadBookshelf(),
        book: book,
        onlyIfPresent: onlyIfPresent,
      );
      _bookshelfStorageFailed = false;
    } else {
      await super.saveBook(book, onlyIfPresent: onlyIfPresent);
    }
  }

  @override
  Future<void> removeBook(String path) async {
    if (_bookshelfStorage case final storage?) {
      await storage.update(_loadBookshelf(), removePath: path);
      _bookshelfStorageFailed = false;
    } else {
      await super.removeBook(path);
    }
  }

  ReaderShortcutBindings _loadShortcutBindings() {
    final rawShortcutBindings = _preferences.getString(_shortcutBindingsKey);
    if (rawShortcutBindings == null || rawShortcutBindings.isEmpty) {
      return ReaderShortcutBindings.defaults;
    }

    try {
      final decoded = jsonDecode(rawShortcutBindings);
      if (decoded is! Map<String, dynamic>) {
        return ReaderShortcutBindings.defaults;
      }
      return ReaderShortcutBindings.fromJson(decoded);
    } catch (_) {
      return ReaderShortcutBindings.defaults;
    }
  }

  List<ReaderBookRecord> _loadBookshelf() {
    final rawBookshelf = _preferences.getString(_bookshelfKey);
    if (rawBookshelf == null || rawBookshelf.isEmpty) {
      return const <ReaderBookRecord>[];
    }

    try {
      final decoded = jsonDecode(rawBookshelf);
      if (decoded is! List<dynamic>) {
        return const <ReaderBookRecord>[];
      }

      return decoded
          .whereType<Map<String, dynamic>>()
          .map(ReaderBookRecord.fromJson)
          .toList(growable: false);
    } catch (_) {
      return const <ReaderBookRecord>[];
    }
  }

  T _enumByName<T extends Enum>(List<T> values, String? name, T fallback) {
    if (name == null) {
      return fallback;
    }

    for (final value in values) {
      if (value.name == name) {
        return value;
      }
    }
    return fallback;
  }

  int _normalizeOpaqueColorValue(int value) {
    return 0xFF000000 | (value & 0x00FFFFFF);
  }

  double _normalizeTextBrightnessFactor(double value) {
    if (value.isNaN) {
      return ReaderSettings.defaultTextBrightnessFactor;
    }

    return value
        .clamp(
          ReaderSettings.minTextBrightnessFactor,
          ReaderSettings.maxTextBrightnessFactor,
        )
        .toDouble();
  }

  double _normalizeFontScale(double value) {
    if (value.isNaN) {
      return ReaderSettings.defaults.fontScale;
    }

    return value
        .clamp(ReaderSettings.minFontScale, ReaderSettings.maxFontScale)
        .toDouble();
  }

  int _normalizeAutoPageInterval(int value) {
    return value.clamp(
      ReaderSettings.minAutoPageIntervalSeconds,
      ReaderSettings.maxAutoPageIntervalSeconds,
    );
  }

  int _normalizePageOverlapLineCount(int value) {
    return value.clamp(
      ReaderSettings.minPageOverlapLineCount,
      ReaderSettings.maxPageOverlapLineCount,
    );
  }

  double _normalizeDoubleSetting(
    double value, {
    required double min,
    required double max,
    required double fallback,
  }) {
    if (value.isNaN) {
      return fallback;
    }

    return value.clamp(min, max).toDouble();
  }
}

class _ReaderPreferenceValues {
  _ReaderPreferenceValues(Map<String, dynamic> initial)
    : values = Map<String, dynamic>.from(initial);

  final Map<String, dynamic> values;

  T? _get<T>(String key) => values[key] is T ? values[key] as T : null;
  String? getString(String key) => _get<String>(key);
  bool? getBool(String key) => _get<bool>(key);
  int? getInt(String key) => _get<int>(key);
  double? getDouble(String key) => _get<num>(key)?.toDouble();

  Future<void> setString(String key, String value) async => values[key] = value;
  Future<void> setBool(String key, bool value) async => values[key] = value;
  Future<void> setInt(String key, int value) async => values[key] = value;
  Future<void> setDouble(String key, double value) async => values[key] = value;
  Future<void> remove(String key) async => values.remove(key);
}

class MemoryReaderPreferencesStore extends ReaderPreferencesStore {
  MemoryReaderPreferencesStore({
    ReaderSettings? initialSettings,
    List<ReaderBookRecord>? initialBookshelf,
    this.hasStorageFailure = false,
  }) : _settings = initialSettings ?? ReaderSettings.defaults,
       _bookshelf = List<ReaderBookRecord>.from(initialBookshelf ?? const []);

  @override
  final bool hasStorageFailure;

  ReaderSettings _settings;
  List<ReaderBookRecord> _bookshelf;

  @override
  Future<ReaderPreferencesSnapshot> loadSnapshot() async {
    return ReaderPreferencesSnapshot(
      settings: _settings,
      bookshelf: List<ReaderBookRecord>.unmodifiable(_bookshelf),
    );
  }

  @override
  Future<void> saveSettings(ReaderSettings settings) async {
    _settings = settings;
  }

  @override
  Future<void> saveBookshelf(List<ReaderBookRecord> bookshelf) async {
    _bookshelf = List<ReaderBookRecord>.from(bookshelf);
  }
}
