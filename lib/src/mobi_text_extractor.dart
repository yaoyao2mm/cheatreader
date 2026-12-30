import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'reader_import_exception.dart';

class MobiExtractedDocument {
  const MobiExtractedDocument({
    required this.rawBytes,
    required this.textEncoding,
    required this.hasMobiHeader,
  });

  final Uint8List rawBytes;
  final int? textEncoding;
  final bool hasMobiHeader;
}

class MobiTextExtractor {
  static const int _pdbHeaderSize = 78;
  static const int _palmDocHeaderSize = 16;
  static const int _compressionNone = 1;
  static const int _compressionPalmDoc = 2;
  static const int _compressionHuffCdic = 17480;
  static const int _maxHuffRecursionDepth = 32;

  static const List<int> _cp1252ExtraCodePoints = <int>[
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
  ];

  MobiExtractedDocument extractRawDocument(List<int> inputBytes) {
    final bytes = inputBytes is Uint8List
        ? inputBytes
        : Uint8List.fromList(inputBytes);
    if (bytes.length < _pdbHeaderSize) {
      throw const FormatException('Invalid PalmDB/MOBI file: header too short');
    }

    final data = ByteData.sublistView(bytes);
    final numRecords = data.getUint16(76, Endian.big);
    if (numRecords < 2) {
      throw const FormatException('Invalid PalmDB/MOBI file: missing records');
    }

    final recordTableEnd = _pdbHeaderSize + numRecords * 8;
    if (bytes.length < recordTableEnd) {
      throw const FormatException(
        'Invalid PalmDB/MOBI file: truncated record table',
      );
    }

    final recordOffsets = List<int>.generate(
      numRecords,
      (index) => data.getUint32(_pdbHeaderSize + index * 8, Endian.big),
      growable: false,
    );

    Uint8List sliceRecord(int recordIndex) {
      final start = recordOffsets[recordIndex];
      final end = recordIndex + 1 < numRecords
          ? recordOffsets[recordIndex + 1]
          : bytes.length;
      if (start < 0 || start > bytes.length || end < start || end > bytes.length) {
        throw FormatException('Invalid MOBI record bounds at index $recordIndex');
      }
      return Uint8List.sublistView(bytes, start, end);
    }

    final record0 = sliceRecord(0);
    if (record0.length < _palmDocHeaderSize) {
      throw const FormatException('Invalid MOBI file: truncated PalmDOC header');
    }

    final r0 = ByteData.sublistView(record0);
    final compression = r0.getUint16(0, Endian.big);
    final textLength = r0.getUint32(4, Endian.big);
    final textRecordCount = r0.getUint16(8, Endian.big);
    final encryptionType = r0.getUint16(12, Endian.big);

    final dbType = _asciiSlice(bytes, 60, 64);
    final dbCreator = _asciiSlice(bytes, 64, 68);
    final hasMobiMagic =
        record0.length >= 24 && _asciiSlice(record0, 16, 20) == 'MOBI';

    if ((hasMobiMagic || (dbType == 'BOOK' && dbCreator == 'MOBI')) &&
        encryptionType != 0) {
      throw const ReaderImportException(
        ReaderImportErrorCode.drmProtected,
        'Encrypted MOBI file is protected by DRM',
      );
    }

    int? textEncoding;
    var extraRecordDataFlags = 0;
    var huffRecordOffset = 0;
    var huffRecordCount = 0;

    if (hasMobiMagic) {
      final mobiHeaderLength = r0.getUint32(20, Endian.big);
      final mobiHeaderEnd = math.min(record0.length, 16 + mobiHeaderLength);
      if (mobiHeaderEnd >= 32) {
        textEncoding = r0.getUint32(28, Endian.big);
      }
      if (mobiHeaderEnd >= 120) {
        huffRecordOffset = r0.getUint32(112, Endian.big);
        huffRecordCount = r0.getUint32(116, Endian.big);
      }
      if (mobiHeaderEnd >= 176) {
        final drmOffset = r0.getUint32(168, Endian.big);
        final drmCount = r0.getUint32(172, Endian.big);
        if (drmOffset != 0xFFFFFFFF && drmCount > 0 && encryptionType != 0) {
          throw const ReaderImportException(
            ReaderImportErrorCode.drmProtected,
            'Encrypted MOBI file is protected by DRM',
          );
        }
      }
      if (mobiHeaderEnd >= 244) {
        extraRecordDataFlags = r0.getUint16(242, Endian.big);
      }
    }

    if (compression != _compressionNone &&
        compression != _compressionPalmDoc &&
        compression != _compressionHuffCdic) {
      throw ReaderImportException(
        ReaderImportErrorCode.unsupportedMobiCompression,
        'Unsupported MOBI compression type: $compression',
      );
    }

    final availableTextRecords = math.min(textRecordCount, numRecords - 1);
    if (availableTextRecords <= 0) {
      throw const FormatException('MOBI file contains no text records');
    }

    _HuffCdicDecoder? huffDecoder;
    if (compression == _compressionHuffCdic) {
      if (huffRecordOffset <= 0 ||
          huffRecordCount < 2 ||
          huffRecordOffset + huffRecordCount > numRecords) {
        throw const FormatException('Invalid HUFF/CDIC record range in MOBI');
      }
      final huffRecord = sliceRecord(huffRecordOffset);
      final cdicRecords = <Uint8List>[
        for (var i = 1; i < huffRecordCount; i += 1)
          sliceRecord(huffRecordOffset + i),
      ];
      huffDecoder = _HuffCdicDecoder(
        huffRecord: huffRecord,
        cdicRecords: cdicRecords,
        maxDepth: _maxHuffRecursionDepth,
      );
    }

    final output = BytesBuilder(copy: false);
    for (var i = 1; i <= availableTextRecords; i += 1) {
      final rawRecord = sliceRecord(i);
      final payload = _stripTrailingExtraData(rawRecord, extraRecordDataFlags);
      if (payload.isEmpty) {
        continue;
      }

      switch (compression) {
        case _compressionNone:
          output.add(payload);
        case _compressionPalmDoc:
          output.add(_decompressPalmDoc(payload));
        case _compressionHuffCdic:
          output.add(huffDecoder!.unpack(payload));
      }
    }

    var rawBytes = output.takeBytes();
    if (textLength > 0 && rawBytes.length > textLength) {
      rawBytes = Uint8List.sublistView(rawBytes, 0, textLength);
    }

    return MobiExtractedDocument(
      rawBytes: rawBytes,
      textEncoding: textEncoding,
      hasMobiHeader: hasMobiMagic,
    );
  }

  static String decodeCp1252(List<int> bytes) {
    final codeUnits = List<int>.filled(bytes.length, 0);
    for (var i = 0; i < bytes.length; i += 1) {
      final b = bytes[i] & 0xFF;
      if (b >= 0x80 && b <= 0x9F) {
        codeUnits[i] = _cp1252ExtraCodePoints[b - 0x80];
      } else {
        codeUnits[i] = b;
      }
    }
    return String.fromCharCodes(codeUnits);
  }

  static String decodeMobiBytes(
    MobiExtractedDocument document, {
    required String Function(List<int> bytes) fallbackDecoder,
  }) {
    final bytes = document.rawBytes;
    if (bytes.isEmpty) {
      return '';
    }

    if (document.textEncoding == 65001) {
      return utf8.decode(bytes, allowMalformed: true);
    }

    if (document.textEncoding == 1252) {
      return decodeCp1252(bytes);
    }

    return fallbackDecoder(bytes);
  }

  static Uint8List _stripTrailingExtraData(Uint8List record, int flags) {
    if (flags == 0 || record.isEmpty) {
      return record;
    }

    var end = record.length;
    for (var bit = 1; bit <= 15; bit += 1) {
      if ((flags & (1 << bit)) == 0) {
        continue;
      }
      if (end <= 0) {
        return Uint8List(0);
      }
      final trailSize = _readBackwardVwi(record, end);
      end = math.max(0, end - trailSize);
    }

    if ((flags & 1) != 0) {
      if (end <= 0) {
        return Uint8List(0);
      }
      final multibyteOverlap = (record[end - 1] & 0x03) + 1;
      end = math.max(0, end - multibyteOverlap);
    }

    return end == record.length ? record : Uint8List.sublistView(record, 0, end);
  }

  static int _readBackwardVwi(Uint8List record, int end) {
    var value = 0;
    var shift = 0;
    var pos = end;
    while (pos > 0 && shift < 28) {
      pos -= 1;
      final byte = record[pos];
      value |= (byte & 0x7F) << shift;
      shift += 7;
      if ((byte & 0x80) != 0) {
        break;
      }
    }
    return value;
  }

  static Uint8List _decompressPalmDoc(Uint8List input) {
    final out = <int>[];
    var i = 0;
    while (i < input.length) {
      final c = input[i++];
      if (c == 0x00 || (c >= 0x09 && c <= 0x7F)) {
        out.add(c);
      } else if (c >= 0x01 && c <= 0x08) {
        final count = math.min(c, input.length - i);
        for (var j = 0; j < count; j += 1) {
          out.add(input[i++]);
        }
      } else if (c >= 0x80 && c <= 0xBF) {
        if (i >= input.length) {
          break;
        }
        final next = input[i++];
        final pair = ((c << 8) | next) & 0x3FFF;
        final distance = pair >> 3;
        final length = (pair & 0x07) + 3;
        if (distance <= 0 || distance > out.length) {
          throw const FormatException(
            'Corrupted PalmDOC LZ77 back-reference in MOBI record',
          );
        }
        for (var j = 0; j < length; j += 1) {
          out.add(out[out.length - distance]);
        }
      } else {
        out.add(0x20);
        out.add(c ^ 0x80);
      }
    }
    return Uint8List.fromList(out);
  }

  static String _asciiSlice(Uint8List bytes, int start, int end) {
    if (start < 0 || end > bytes.length || start > end) {
      return '';
    }
    return String.fromCharCodes(bytes.sublist(start, end));
  }
}

class _HuffDict1Entry {
  const _HuffDict1Entry({
    required this.codelen,
    required this.term,
    required this.maxcode,
  });

  final int codelen;
  final bool term;
  final int maxcode;
}

class _CdicEntry {
  _CdicEntry({required this.bytes, required this.unpacked});

  Uint8List bytes;
  bool unpacked;
}

class _HuffCdicDecoder {
  _HuffCdicDecoder({
    required Uint8List huffRecord,
    required List<Uint8List> cdicRecords,
    required this.maxDepth,
  }) {
    _loadHuff(huffRecord);
    for (final cdic in cdicRecords) {
      _loadCdic(cdic);
    }
  }

  final int maxDepth;
  late final List<_HuffDict1Entry> _dict1;
  late final List<int> _mincode;
  late final List<int> _maxcode;
  final List<_CdicEntry> _dictionary = <_CdicEntry>[];

  void _loadHuff(Uint8List huff) {
    if (huff.length < 24 ||
        String.fromCharCodes(huff.sublist(0, 4)) != 'HUFF') {
      throw const FormatException('Invalid HUFF header in MOBI');
    }
    final data = ByteData.sublistView(huff);
    final headerLen = data.getUint32(4, Endian.big);
    if (headerLen < 24) {
      throw const FormatException('Invalid HUFF header length in MOBI');
    }
    final off1 = data.getUint32(8, Endian.big);
    final off2 = data.getUint32(12, Endian.big);
    if (off1 + 256 * 4 > huff.length || off2 + 64 * 4 > huff.length) {
      throw const FormatException('Truncated HUFF tables in MOBI');
    }

    _dict1 = List<_HuffDict1Entry>.generate(256, (index) {
      final v = data.getUint32(off1 + index * 4, Endian.big);
      final codelen = v & 0x1F;
      final term = (v & 0x80) != 0;
      final rawMax = v >> 8;
      final shiftedMax = codelen == 0
          ? 0
          : ((rawMax + 1) << (32 - codelen)) - 1;
      return _HuffDict1Entry(codelen: codelen, term: term, maxcode: shiftedMax);
    }, growable: false);

    _mincode = List<int>.filled(33, 0);
    _maxcode = List<int>.filled(33, 0);
    for (var codelen = 1; codelen <= 32; codelen += 1) {
      final base = off2 + (codelen - 1) * 8;
      final rawMin = data.getUint32(base, Endian.big);
      final rawMax = data.getUint32(base + 4, Endian.big);
      final shift = 32 - codelen;
      _mincode[codelen] = rawMin << shift;
      _maxcode[codelen] = (shift == 31 && rawMax >= 0xFFFFFFFF)
          ? 0x7FFFFFFFFFFFFFFF
          : ((rawMax + 1) << shift) - 1;
    }
  }

  void _loadCdic(Uint8List cdic) {
    if (cdic.length < 16 ||
        String.fromCharCodes(cdic.sublist(0, 4)) != 'CDIC') {
      throw const FormatException('Invalid CDIC header in MOBI');
    }
    final data = ByteData.sublistView(cdic);
    final headerLen = data.getUint32(4, Endian.big);
    if (headerLen < 16) {
      throw const FormatException('Invalid CDIC header length in MOBI');
    }
    final phrases = data.getUint32(8, Endian.big);
    final bits = data.getUint32(12, Endian.big);
    if (bits > 20) {
      throw const FormatException('Invalid CDIC bits value in MOBI');
    }

    final remaining = phrases - _dictionary.length;
    if (remaining <= 0) {
      return;
    }
    final count = math.min(1 << bits, remaining);
    if (headerLen + count * 2 > cdic.length) {
      throw const FormatException('Truncated CDIC offset table in MOBI');
    }

    for (var i = 0; i < count; i += 1) {
      final entryOffset =
          headerLen + data.getUint16(headerLen + i * 2, Endian.big);
      if (entryOffset + 2 > cdic.length) {
        throw const FormatException('Invalid CDIC phrase offset in MOBI');
      }
      final blen = data.getUint16(entryOffset, Endian.big);
      final unpacked = (blen & 0x8000) != 0;
      final sliceLen = blen & 0x7FFF;
      final sliceStart = entryOffset + 2;
      final sliceEnd = sliceStart + sliceLen;
      if (sliceEnd > cdic.length) {
        throw const FormatException('Truncated CDIC phrase slice in MOBI');
      }
      _dictionary.add(
        _CdicEntry(
          bytes: Uint8List.sublistView(cdic, sliceStart, sliceEnd),
          unpacked: unpacked,
        ),
      );
    }
  }

  Uint8List unpack(Uint8List section) {
    return _unpackRecursive(section, depth: 0, activeIndices: <int>{});
  }

  Uint8List _unpackRecursive(
    Uint8List section, {
    required int depth,
    required Set<int> activeIndices,
  }) {
    if (depth > maxDepth) {
      throw const FormatException('HUFF/CDIC recursion limit exceeded in MOBI');
    }

    final output = BytesBuilder(copy: false);
    var bitsLeft = section.length * 8;
    var bytePos = 0;
    var bitBuffer = 0;
    var bufferedBits = 0;

    void fillBuffer() {
      while (bufferedBits <= 48 && bytePos < section.length) {
        bitBuffer = (bitBuffer << 8) | section[bytePos++];
        bufferedBits += 8;
      }
    }

    while (bitsLeft > 0) {
      fillBuffer();
      final available = bufferedBits;
      final code = available >= 32
          ? (bitBuffer >>> (available - 32)) & 0xFFFFFFFF
          : ((bitBuffer << (32 - available)) & 0xFFFFFFFF);

      final entry = _dict1[(code >>> 24) & 0xFF];
      var codelen = entry.codelen;
      if (codelen <= 0 || codelen > 32) {
        throw const FormatException('Invalid HUFF code length in MOBI');
      }

      var maxcode = entry.maxcode;
      if (!entry.term) {
        while (codelen < 32 && code < _mincode[codelen]) {
          codelen += 1;
        }
        maxcode = _maxcode[codelen];
      }

      if (codelen > bitsLeft) {
        break;
      }

      bitsLeft -= codelen;
      bufferedBits -= codelen;
      if (bufferedBits == 0) {
        bitBuffer = 0;
      } else {
        bitBuffer &= (1 << bufferedBits) - 1;
      }

      final r = (maxcode - code) >>> (32 - codelen);
      if (r < 0 || r >= _dictionary.length) {
        throw FormatException('HUFF/CDIC dictionary index out of range: $r');
      }

      final dictEntry = _dictionary[r];
      if (!dictEntry.unpacked) {
        if (!activeIndices.add(r)) {
          throw const FormatException('Cyclic HUFF/CDIC dictionary reference');
        }
        try {
          dictEntry.bytes = _unpackRecursive(
            dictEntry.bytes,
            depth: depth + 1,
            activeIndices: activeIndices,
          );
          dictEntry.unpacked = true;
        } finally {
          activeIndices.remove(r);
        }
      }

      output.add(dictEntry.bytes);
    }

    return output.takeBytes();
  }
}
