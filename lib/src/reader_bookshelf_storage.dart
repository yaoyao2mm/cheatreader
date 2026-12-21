import 'dart:io';

import 'reader_book.dart';
import 'reader_json_storage.dart';

class ReaderBookshelfStorage {
  ReaderBookshelfStorage(this.resolveDirectory);

  final Future<Directory> Function() resolveDirectory;

  Future<List<ReaderBookRecord>> load(
    List<ReaderBookRecord> legacyBooks,
  ) async => (await _storage.transact((books) => books ?? legacyBooks))!;

  Future<List<ReaderBookRecord>?> readExisting() =>
      _storage.transact((books) => books);

  Future<List<ReaderBookRecord>> update(
    List<ReaderBookRecord> legacyBooks, {
    ReaderBookRecord? book,
    String? removePath,
    List<ReaderBookRecord>? replace,
    bool onlyIfPresent = false,
  }) async {
    final updated = await _storage.transact((stored) {
      final books = stored ?? legacyBooks;
      if (replace != null) return replace;
      if (book != null &&
          onlyIfPresent &&
          !books.any((item) => item.path == book.path)) {
        return stored;
      }
      final result = <String, ReaderBookRecord>{
        for (final item in books) item.path: item,
      };
      if (removePath != null) result.remove(removePath);
      if (book != null && (!onlyIfPresent || result.containsKey(book.path))) {
        result[book.path] = book;
      }
      return result.values.toList();
    });
    return updated ?? legacyBooks;
  }

  late final _storage = ReaderJsonStorage<List<ReaderBookRecord>>(
    resolveDirectory: resolveDirectory,
    fileName: 'bookshelf.json',
    decode: (value) {
      if (value is! List ||
          value.any((item) => item is! Map<String, dynamic>)) {
        throw const FormatException('Invalid bookshelf');
      }
      return value
          .cast<Map<String, dynamic>>()
          .map(ReaderBookRecord.fromJson)
          .toList();
    },
    encode: (books) => books.map((book) => book.toJson()).toList(),
  );
}
