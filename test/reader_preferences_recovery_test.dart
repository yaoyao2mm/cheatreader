import 'dart:convert';
import 'dart:io';

import 'package:cheatreader/src/reader_bookshelf_storage.dart';
import 'package:cheatreader/src/reader_json_storage.dart';
import 'package:cheatreader/src/reader_preferences.dart';
import 'package:cheatreader/src/reader_settings.dart';
import 'package:cheatreader/src/reader_shortcuts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late ReaderJsonStorage<Map<String, dynamic>> settingsStorage;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'reader.fontScale': 1.2,
      'reader.lightSettingsPanel': true,
    });
    directory = await Directory.systemTemp.createTemp('reader-settings-test-');
    settingsStorage = ReaderJsonStorage(
      resolveDirectory: () async => directory,
      fileName: 'settings.json',
      decode: (value) {
        if (value is! Map<String, dynamic>) {
          throw const FormatException('Settings');
        }
        return value;
      },
      encode: (value) => value,
    );
  });
  tearDown(() => directory.delete(recursive: true));

  Future<SharedPreferencesReaderPreferencesStore> openStore() =>
      SharedPreferencesReaderPreferencesStore.create(
        settingsStorage: settingsStorage,
      );

  test(
    'migrates settings once and restores them without legacy preferences',
    () async {
      final store = await openStore();
      expect((await store.loadSnapshot()).settings.fontScale, 1.2);
      final settings = ReaderSettings.defaults.copyWith(
        fontScale: 0.8,
        lightSettingsPanel: true,
        readingAnimationEnabled: false,
        textColorMode: ReaderTextColorMode.custom,
        customTextColorValue: 0xFF123456,
        shortcutBindings: ReaderShortcutBindings.defaults.copyWith(
          autoPage: ReaderShortcutKey.disabled,
          bossKey: ReaderShortcutKey.disabled,
        ),
      );
      await store.saveSettings(settings);
      SharedPreferences.setMockInitialValues({});
      final restored = (await (await openStore()).loadSnapshot()).settings;
      expect(restored.fontScale, 0.8);
      expect(restored.lightSettingsPanel, isTrue);
      expect(restored.readingAnimationEnabled, isFalse);
      expect(restored.customTextColorValue, 0xFF123456);
      expect(restored.shortcutBindings.autoPage.isDisabled, isTrue);
      expect(restored.shortcutBindings.bossKey.isDisabled, isTrue);
    },
  );

  test('serializes overlapping saves into complete snapshots', () async {
    final store = await openStore();
    await Future.wait([
      store.saveSettings(
        ReaderSettings.defaults.copyWith(
          fontScale: 0.7,
          lightSettingsPanel: true,
        ),
      ),
      store.saveSettings(
        ReaderSettings.defaults.copyWith(
          fontScale: 1.3,
          lightSettingsPanel: false,
        ),
      ),
    ]);
    final restored = (await (await openStore()).loadSnapshot()).settings;
    expect(restored.fontScale, 1.3);
    expect(restored.lightSettingsPanel, isFalse);
  });

  test('restores corrupt settings from backup', () async {
    final store = await openStore();
    await store.saveSettings(ReaderSettings.defaults.copyWith(fontScale: 0.7));
    await File('${directory.path}/settings.json').writeAsString('{broken');
    SharedPreferences.setMockInitialValues({});
    final restored = (await (await openStore()).loadSnapshot()).settings;
    expect(restored.fontScale, 1.2);
    expect(restored.lightSettingsPanel, isTrue);
    expect(
      jsonDecode(await File('${directory.path}/settings.json').readAsString()),
      isA<Map>(),
    );
  });

  test(
    'legacy read failure does not initialize empty disk snapshots',
    () async {
      final bookshelfStorage = ReaderBookshelfStorage(() async => directory);
      final store = await SharedPreferencesReaderPreferencesStore.create(
        settingsStorage: settingsStorage,
        bookshelfStorage: bookshelfStorage,
        loadLegacy: () async =>
            throw const FormatException('Unavailable legacy data'),
      );
      expect((await store.loadSnapshot()).bookshelf, isEmpty);
      expect(store.hasStorageFailure, isTrue);
      expect(await File('${directory.path}/settings.json').exists(), isFalse);
      expect(await File('${directory.path}/bookshelf.json').exists(), isFalse);
      expect(
        (await (await openStore()).loadSnapshot()).settings.fontScale,
        1.2,
      );
    },
  );

  test('existing disk settings work even if legacy preferences fail', () async {
    await openStore();
    final store = await SharedPreferencesReaderPreferencesStore.create(
      settingsStorage: settingsStorage,
      loadLegacy: () async =>
          throw const FormatException('Unavailable legacy data'),
    );
    expect((await store.loadSnapshot()).settings.fontScale, 1.2);
    expect(store.hasStorageFailure, isFalse);
  });

  test(
    'failed settings writes preserve corrupt files and allow retry',
    () async {
      final store = await openStore();
      final primary = File('${directory.path}/settings.json');
      final backup = File('${primary.path}.bak');
      final validBackup = await backup.readAsString();
      await primary.writeAsString('{broken');
      await backup.writeAsString('[]');
      final changed = ReaderSettings.defaults.copyWith(fontScale: 0.8);

      await expectLater(store.saveSettings(changed), throwsFormatException);
      expect(store.hasStorageFailure, isTrue);
      expect(await primary.readAsString(), '{broken');
      expect(await backup.readAsString(), '[]');

      await backup.writeAsString(validBackup);
      await store.saveSettings(changed);
      expect(store.hasStorageFailure, isFalse);
      expect(
        (await (await openStore()).loadSnapshot()).settings.fontScale,
        0.8,
      );
    },
  );

  test(
    'bookshelf corruption preserves settings and reports storage failure',
    () async {
      await File('${directory.path}/bookshelf.json').writeAsString('{broken');
      final store = await SharedPreferencesReaderPreferencesStore.create(
        settingsStorage: settingsStorage,
        bookshelfStorage: ReaderBookshelfStorage(() async => directory),
      );
      final snapshot = await store.loadSnapshot();
      expect(snapshot.settings.fontScale, 1.2);
      expect(store.hasStorageFailure, isTrue);
      expect(
        await File('${directory.path}/bookshelf.json').readAsString(),
        '{broken',
      );
    },
  );

  test('malformed individual preference types use field defaults', () async {
    SharedPreferences.setMockInitialValues({
      'reader.fontScale': 'bad-value',
      'reader.lightSettingsPanel': 1,
      'reader.alwaysOnTop': true,
    });
    final snapshot = await (await openStore()).loadSnapshot();
    expect(snapshot.settings.fontScale, ReaderSettings.defaults.fontScale);
    expect(snapshot.settings.lightSettingsPanel, isFalse);
    expect(snapshot.settings.alwaysOnTop, isTrue);
  });
}
