import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Serializes disk transactions across callers and desktop processes.
/// The previous valid document is retained in a separately replaced backup.
class ReaderJsonStorage<T extends Object> {
  ReaderJsonStorage({
    required this.resolveDirectory,
    required this.fileName,
    required this.decode,
    required this.encode,
  });

  final Future<Directory> Function() resolveDirectory;
  final String fileName;
  final T Function(Object? value) decode;
  final Object Function(T value) encode;
  static final Map<String, Future<void>> _queues = {};

  Future<T?> transact(T? Function(T? value) change) async {
    final directory = await resolveDirectory();
    await directory.create(recursive: true);
    final file = File('${directory.path}/$fileName');
    final previous = _queues[file.absolute.path] ?? Future<void>.value();
    final operation = previous.then((_) async {
      final lock = await _retry(
        () => File('${file.path}.lock').open(mode: FileMode.append),
      );
      try {
        await lock.lock(FileLock.blockingExclusive);
        T? current;
        String? validDocument;
        Object? readError;
        var needsRepair = false;
        for (final candidate in [file, File('${file.path}.bak')]) {
          if (!await candidate.exists()) continue;
          try {
            final document = await _retry(candidate.readAsString);
            current = decode(jsonDecode(document));
            validDocument = document;
            needsRepair = candidate.path != file.path;
            break;
          } on FormatException catch (error) {
            readError = error;
          } on TypeError catch (error) {
            readError = FormatException('Invalid $fileName', error.toString());
          }
        }
        if (current == null && readError != null) throw readError;
        final updated = change(current);
        if (updated != null && (needsRepair || !identical(updated, current))) {
          final document = jsonEncode(encode(updated));
          if (!needsRepair) {
            await _replace(File('${file.path}.bak'), validDocument ?? document);
          }
          await _replace(file, document);
        }
        return updated;
      } finally {
        await lock.close();
      }
    });
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _queues[file.absolute.path] = settled;
    try {
      return await operation;
    } finally {
      if (identical(_queues[file.absolute.path], settled)) {
        _queues.remove(file.absolute.path);
      }
    }
  }

  Future<void> _replace(File file, String document) async {
    final temporary = File('${file.path}.$pid.tmp');
    try {
      await _retry(() => temporary.writeAsString(document, flush: true));
      await _retry(() => temporary.rename(file.path));
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  // Security scanners can briefly hold a file open on Windows.
  Future<R> _retry<R>(Future<R> Function() operation) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await operation();
      } on FileSystemException {
        if (attempt == 2) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 50 * (attempt + 1)));
      }
    }
  }
}
