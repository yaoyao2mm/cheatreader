enum ReaderImportErrorCode {
  drmProtected,
  unsupportedMobiCompression,
}

class ReaderImportException implements Exception {
  const ReaderImportException(this.code, [this.message]);

  final ReaderImportErrorCode code;
  final String? message;

  @override
  String toString() => message == null
      ? 'ReaderImportException($code)'
      : 'ReaderImportException($code: $message)';
}
