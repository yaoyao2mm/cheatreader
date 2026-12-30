import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:archive/archive.dart';
import 'package:cheatreader/src/reader_import_service.dart';
import 'package:enough_convert/gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

void main() {
  group('FileSelectorReaderImportService', () {
    test('decodes GBK encoded txt files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/龙骨焚箱.txt');
      await file.writeAsBytes(gbk.encode('龙骨焚箱\n第一章'));

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.displayName, '龙骨焚箱.txt');
      expect(imported.content, '龙骨焚箱\n第一章');

      await tempDirectory.delete(recursive: true);
    });

    test('compacts excessive blank lines in txt files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/空白行过多.txt');
      await file.writeAsString('第一段\n\n\n\n第二段');

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '第一段\n第二段');

      await tempDirectory.delete(recursive: true);
    });

    test('keeps normal line breaks in txt files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/普通换行.txt');
      await file.writeAsString('第一行\n第二行\n第三行');

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '第一行\n第二行\n第三行');

      await tempDirectory.delete(recursive: true);
    });

    test('round-trips UTF-8 Japanese text without changing encoding', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final source = File('${tempDirectory.path}/japanese.txt');
      const content = '安達としまむら\nあの子のことを考えていた。\n夏休みが始まる。';
      await source.writeAsString(content, encoding: utf8);

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(source.path);
      final stored = File('${tempDirectory.path}/stored.txt');
      await stored.writeAsString(imported.content, encoding: utf8);
      final restored = await service.openTxtFile(stored.path);

      expect(imported.content, content);
      expect(restored.content, content);
      expect('\n'.allMatches(restored.content), hasLength(2));

      await tempDirectory.delete(recursive: true);
    });

    test('decodes UTF-16LE txt files without BOM', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/无标记编码.txt');
      final codeUnits = '第一行\n第二行'.codeUnits;
      final bytes = BytesBuilder();
      for (final codeUnit in codeUnits) {
        bytes
          ..addByte(codeUnit & 0xFF)
          ..addByte(codeUnit >> 8);
      }
      await file.writeAsBytes(bytes.toBytes());

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.displayName, '无标记编码.txt');
      expect(imported.content, '第一行\n第二行');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from markdown files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/目录.md');
      await file.writeAsString('# 标题\n\n- 第一项\n- [第二项](https://example.com)\n');

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '标题\n第一项\n第二项');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from html files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/chapter.html');
      await file.writeAsString(
        '<html><body><h1>标题</h1><p>第一段</p><p>第二段</p></body></html>',
      );

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '标题\n第一段\n第二段');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from html files with comment nodes', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/chapter.html');
      await file.writeAsString(
        '<html><body><!-- 注释 --><h1>标题</h1><p>第一段</p><!-- 另一个注释 --><p>第二段</p></body></html>',
      );

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '标题\n第一段\n第二段');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from fb2 files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/story.fb2');
      await file.writeAsString('''
<?xml version="1.0" encoding="utf-8"?>
<FictionBook>
  <body>
    <section>
      <title><p>标题</p></title>
      <p>第一段</p>
      <p>第二段</p>
    </section>
  </body>
</FictionBook>
''');

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '标题\n第一段\n第二段');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from epub files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/novel.epub');

      final containerXml = Uint8List.fromList(
        utf8.encode('''
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
'''),
      );
      final contentOpf = Uint8List.fromList(
        utf8.encode('''
<?xml version="1.0" encoding="utf-8"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf">
  <manifest>
    <item id="chapter1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
    <item id="chapter2" href="chapter2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="chapter1"/>
    <itemref idref="chapter2"/>
  </spine>
</package>
'''),
      );
      final chapter1 = Uint8List.fromList(
        utf8.encode('<html><body><h1>第一章</h1><p>第一段</p></body></html>'),
      );
      final chapter2 = Uint8List.fromList(
        utf8.encode('<html><body><h1>第二章</h1><p>第二段</p></body></html>'),
      );
      final archive = Archive()
        ..addFile(
          ArchiveFile(
            'META-INF/container.xml',
            containerXml.length,
            containerXml,
          ),
        )
        ..addFile(
          ArchiveFile('OEBPS/content.opf', contentOpf.length, contentOpf),
        )
        ..addFile(
          ArchiveFile('OEBPS/chapter1.xhtml', chapter1.length, chapter1),
        )
        ..addFile(
          ArchiveFile('OEBPS/chapter2.xhtml', chapter2.length, chapter2),
        );

      await file.writeAsBytes(ZipEncoder().encode(archive));

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, '第一章\n第一段\n第二章\n第二段');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from docx files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/chapter.docx');
      final documentXml = Uint8List.fromList(
        utf8.encode('''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p><w:r><w:t>Heading</w:t></w:r></w:p>
    <w:p><w:r><w:t>First paragraph</w:t></w:r></w:p>
    <w:p><w:r><w:t>Second paragraph</w:t></w:r></w:p>
  </w:body>
</w:document>
'''),
      );
      final archive = Archive()
        ..addFile(
          ArchiveFile('word/document.xml', documentXml.length, documentXml),
        );
      await file.writeAsBytes(ZipEncoder().encode(archive));

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, 'Heading\nFirst paragraph\nSecond paragraph');

      await tempDirectory.delete(recursive: true);
    });

    test('extracts readable text from pdf files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/chapter.pdf');
      final document = PdfDocument();
      final page = document.pages.add();
      page.graphics.drawString(
        'Chapter One\nFirst paragraph',
        PdfStandardFont(PdfFontFamily.helvetica, 12),
        bounds: const Rect.fromLTWH(0, 0, 400, 200),
      );
      final bytes = await document.save();
      document.dispose();
      await file.writeAsBytes(bytes, flush: true);

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, contains('Chapter One'));
      expect(imported.content, contains('First paragraph'));
      expect(imported.content, isNot(contains('\n\n')));

      await tempDirectory.delete(recursive: true);
    });

    test('rejects pdf files without readable text', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-import-test',
      );
      final file = File('${tempDirectory.path}/scan.pdf');
      final document = PdfDocument();
      document.pages.add();
      final bytes = await document.save();
      document.dispose();
      await file.writeAsBytes(bytes, flush: true);

      final service = FileSelectorReaderImportService();

      await expectLater(
        service.openTxtFile(file.path),
        throwsA(isA<FormatException>()),
      );

      await tempDirectory.delete(recursive: true);
    });

    test('recognizes mobi, prc, and azw extensions', () {
      final service = FileSelectorReaderImportService();
      expect(service.isSupportedTextFilePath('/books/novel.mobi'), isTrue);
      expect(service.isSupportedTextFilePath('/books/novel.MOBI'), isTrue);
      expect(service.isSupportedTextFilePath('/books/legacy.prc'), isTrue);
      expect(service.isSupportedTextFilePath('/books/kindle.azw'), isTrue);
    });

    test(
      'extracts UTF-8 HTML text and pagebreaks from uncompressed mobi',
      () async {
        final tempDirectory = await Directory.systemTemp.createTemp(
          'cheatreader-mobi-test',
        );
        final file = File('${tempDirectory.path}/sample.mobi');
        final htmlBytes = utf8.encode(
          '<html><body><h1>第一章</h1><p>第一段内容。</p>'
          '<mbp:pagebreak/><h2>第二章</h2><p>第二段内容。</p></body></html>',
        );
        await file.writeAsBytes(
          _buildTestMobi(
            textRecords: [Uint8List.fromList(htmlBytes)],
            compression: 1,
            textEncoding: 65001,
          ),
        );

        final service = FileSelectorReaderImportService();
        final imported = await service.openTxtFile(file.path);

        expect(imported.displayName, 'sample.mobi');
        expect(imported.content, '第一章\n第一段内容。\n第二章\n第二段内容。');

        await tempDirectory.delete(recursive: true);
      },
    );

    test(
      'decompresses PalmDOC LZ77 records and strips trailing extra bytes',
      () async {
        final tempDirectory = await Directory.systemTemp.createTemp(
          'cheatreader-mobi-palmdoc',
        );
        final file = File('${tempDirectory.path}/palmdoc.mobi');

        // Build two records with UTF-8 Chinese + repeated phrases compressed
        // with PalmDOC LZ77, plus multibyte overlap (bit 0) and backward VWI
        // extra data (bit 1) appended to record 1.
        final part1Plain = utf8.encode('<p>hello world hello world 你好');
        final part2Plain = utf8.encode('世界</p><p>end of book</p>');

        final compressed1 = _compressPalmDocForTest(part1Plain);
        // Mobipocket trailing order in record:
        // [compressed] [bit-0 multibyte overlap] [bit-2 extra] [bit-1 extra]
        final record1WithExtras = Uint8List.fromList([
          ...compressed1,
          0xE4, 0x01, // bit 0 multibyte overlap ((0x01 & 3) + 1 = 2 bytes)
          0xCC, 0x82, // bit 2 extra data (total 2 bytes)
          0xAA, 0xBB, 0x83, // bit 1 extra data (total 3 bytes)
        ]);
        final compressed2 = _compressPalmDocForTest(part2Plain);
        final record2WithExtras = Uint8List.fromList([
          ...compressed2,
          0x00, // bit 0 multibyte overlap ((0x00 & 3) + 1 = 1 byte)
          0x81, // bit 2 extra data (total 1 byte)
          0x81, // bit 1 extra data (total 1 byte)
        ]);

        await file.writeAsBytes(
          _buildTestMobi(
            textRecords: [record1WithExtras, record2WithExtras],
            compression: 2,
            textLength: part1Plain.length + part2Plain.length,
            textEncoding: 65001,
            extraRecordDataFlags: 0x0007,
          ),
        );

        final service = FileSelectorReaderImportService();
        final imported = await service.openTxtFile(file.path);

        expect(imported.content, 'hello world hello world 你好世界\nend of book');

        await tempDirectory.delete(recursive: true);
      },
    );

    test('decodes CP1252 azw files and plain PalmDOC prc files', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-mobi-cp1252',
      );
      final azwFile = File('${tempDirectory.path}/classic.azw');
      // CP1252 bytes for: <p>“Hello” — world…</p>
      final cp1252Bytes = Uint8List.fromList([
        ...ascii.encode('<p>'),
        0x93, ...ascii.encode('Hello'), 0x94,
        ...ascii.encode(' '), 0x97, ...ascii.encode(' world'), 0x85,
        ...ascii.encode('</p>'),
      ]);
      await azwFile.writeAsBytes(
        _buildTestMobi(
          textRecords: [cp1252Bytes],
          compression: 1,
          textEncoding: 1252,
        ),
      );

      final prcFile = File('${tempDirectory.path}/plain.prc');
      final plainBytes = Uint8List.fromList(utf8.encode('Line A\nLine B'));
      await prcFile.writeAsBytes(
        _buildTestMobi(
          textRecords: [plainBytes],
          compression: 1,
          includeMobiHeader: false,
          dbType: 'TEXt',
          dbCreator: 'REAd',
        ),
      );

      final service = FileSelectorReaderImportService();
      final importedAzw = await service.openTxtFile(azwFile.path);
      final importedPrc = await service.openTxtFile(prcFile.path);

      expect(importedAzw.content, '“Hello” — world…');
      expect(importedPrc.content, 'Line A\nLine B');

      await tempDirectory.delete(recursive: true);
    });

    test('decompresses HUFF/CDIC mobi files including nested phrases', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-mobi-huff',
      );
      final file = File('${tempDirectory.path}/huff.mobi');
      await file.writeAsBytes(_buildTestHuffCdicMobi());

      final service = FileSelectorReaderImportService();
      final imported = await service.openTxtFile(file.path);

      expect(imported.content, 'Hello MOBIHello MOBI!Hello MOBI');

      await tempDirectory.delete(recursive: true);
    });

    test('rejects DRM-protected mobi files with typed exception', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-mobi-drm',
      );
      final file = File('${tempDirectory.path}/protected.mobi');
      await file.writeAsBytes(
        _buildTestMobi(
          textRecords: [Uint8List.fromList(utf8.encode('secret'))],
          compression: 1,
          encryptionType: 2,
        ),
      );

      final service = FileSelectorReaderImportService();
      await expectLater(
        service.openTxtFile(file.path),
        throwsA(
          isA<ReaderImportException>().having(
            (error) => error.code,
            'code',
            ReaderImportErrorCode.drmProtected,
          ),
        ),
      );

      await tempDirectory.delete(recursive: true);
    });

    test('rejects unsupported mobi compression with typed exception', () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'cheatreader-mobi-comp',
      );
      final file = File('${tempDirectory.path}/unknown.mobi');
      await file.writeAsBytes(
        _buildTestMobi(
          textRecords: [Uint8List.fromList(utf8.encode('data'))],
          compression: 99,
        ),
      );

      final service = FileSelectorReaderImportService();
      await expectLater(
        service.openTxtFile(file.path),
        throwsA(
          isA<ReaderImportException>().having(
            (error) => error.code,
            'code',
            ReaderImportErrorCode.unsupportedMobiCompression,
          ),
        ),
      );

      await tempDirectory.delete(recursive: true);
    });
  });
}

Uint8List _buildTestMobi({
  required List<Uint8List> textRecords,
  required int compression,
  int? textLength,
  int encryptionType = 0,
  int textEncoding = 65001,
  int extraRecordDataFlags = 0,
  bool includeMobiHeader = true,
  String dbType = 'BOOK',
  String dbCreator = 'MOBI',
  List<Uint8List> trailingRecords = const <Uint8List>[],
  int huffRecordOffset = 0,
  int huffRecordCount = 0,
}) {
  final computedTextLength =
      textLength ?? textRecords.fold<int>(0, (sum, r) => sum + r.length);
  final record0Length = includeMobiHeader ? 248 : 16;
  final record0 = ByteData(record0Length);
  record0.setUint16(0, compression, Endian.big);
  record0.setUint32(4, computedTextLength, Endian.big);
  record0.setUint16(8, textRecords.length, Endian.big);
  record0.setUint16(10, 4096, Endian.big);
  record0.setUint16(12, encryptionType, Endian.big);

  final record0Bytes = record0.buffer.asUint8List();
  if (includeMobiHeader) {
    record0Bytes.setRange(16, 20, ascii.encode('MOBI'));
    record0.setUint32(20, 232, Endian.big);
    record0.setUint32(24, 2, Endian.big);
    record0.setUint32(28, textEncoding, Endian.big);
    record0.setUint32(112, huffRecordOffset, Endian.big);
    record0.setUint32(116, huffRecordCount, Endian.big);
    record0.setUint32(168, 0xFFFFFFFF, Endian.big);
    record0.setUint16(242, extraRecordDataFlags, Endian.big);
  }

  final allRecords = <Uint8List>[
    record0Bytes,
    ...textRecords,
    ...trailingRecords,
  ];
  final headerSize = 78 + allRecords.length * 8 + 2;
  final totalSize = allRecords.fold<int>(headerSize, (sum, r) => sum + r.length);
  final fileBytes = Uint8List(totalSize);
  final header = ByteData.sublistView(fileBytes);
  fileBytes.setRange(0, 9, ascii.encode('TestBook\x00'));
  fileBytes.setRange(60, 64, ascii.encode(dbType));
  fileBytes.setRange(64, 68, ascii.encode(dbCreator));
  header.setUint16(76, allRecords.length, Endian.big);

  var offset = headerSize;
  for (var i = 0; i < allRecords.length; i += 1) {
    header.setUint32(78 + i * 8, offset, Endian.big);
    fileBytes.setRange(offset, offset + allRecords[i].length, allRecords[i]);
    offset += allRecords[i].length;
  }
  return fileBytes;
}

Uint8List _compressPalmDocForTest(List<int> input) {
  final out = <int>[];
  var i = 0;
  while (i < input.length) {
    var bestLen = 0;
    var bestDist = 0;
    final maxDist = i < 2047 ? i : 2047;
    for (var dist = 1; dist <= maxDist; dist += 1) {
      var len = 0;
      while (len < 10 &&
          i + len < input.length &&
          input[i - dist + len] == input[i + len]) {
        len += 1;
      }
      if (len >= 3 && len > bestLen) {
        bestLen = len;
        bestDist = dist;
      }
    }
    if (bestLen >= 3) {
      final pair = 0x8000 | (bestDist << 3) | (bestLen - 3);
      out.add((pair >> 8) & 0xFF);
      out.add(pair & 0xFF);
      i += bestLen;
      continue;
    }

    final b = input[i];
    if (b == 0x20 && i + 1 < input.length && input[i + 1] >= 0x40 && input[i + 1] <= 0x7F) {
      out.add(input[i + 1] ^ 0x80);
      i += 2;
    } else if (b == 0x00 || (b >= 0x09 && b <= 0x7F)) {
      out.add(b);
      i += 1;
    } else {
      final literalChunk = <int>[];
      while (i < input.length &&
          literalChunk.length < 8 &&
          (input[i] < 0x09 || input[i] > 0x7F) &&
          input[i] != 0x00) {
        literalChunk.add(input[i++]);
      }
      out.add(literalChunk.length);
      out.addAll(literalChunk);
    }
  }
  return Uint8List.fromList(out);
}

Uint8List _buildTestHuffCdicMobi() {
  // Build a valid HUFF record with:
  // - dict1:
  //   0xC0..0xFF -> codelen=2, term=1, rawMax=3 (maps prefix 11 -> r=0)
  //   0x80..0xBF -> codelen=2, term=1, rawMax=3 (maps prefix 10 -> r=1)
  //   0x60..0x7F -> codelen=3, term=1, rawMax=5 (maps prefix 011 -> r=2)
  //   0x00       -> codelen=9, term=0, rawMax=0 (falls through to dict2 len=9)
  // - dict2:
  //   len=9: min=0, max=3 (maps 9-bit code 000000000 -> r=3)
  final huff = Uint8List(24 + 256 * 4 + 64 * 4);
  final huffView = ByteData.sublistView(huff);
  huff.setRange(0, 4, ascii.encode('HUFF'));
  huffView.setUint32(4, 24, Endian.big);
  huffView.setUint32(8, 24, Endian.big);
  huffView.setUint32(12, 24 + 256 * 4, Endian.big);

  for (var b = 0; b < 256; b += 1) {
    int entry;
    if (b >= 0xC0) {
      entry = (3 << 8) | 0x80 | 2;
    } else if (b >= 0x80) {
      entry = (3 << 8) | 0x80 | 2;
    } else if (b >= 0x60 && b <= 0x7F) {
      entry = (5 << 8) | 0x80 | 3;
    } else {
      entry = 9;
    }
    huffView.setUint32(24 + b * 4, entry, Endian.big);
  }
  final dict2Base = 24 + 256 * 4;
  // codelen = 9 -> index 8
  huffView.setUint32(dict2Base + 8 * 8, 0, Endian.big);
  huffView.setUint32(dict2Base + 8 * 8 + 4, 3, Endian.big);

  // Build CDIC record with 4 phrases:
  // r=0: leaf "Hello "
  // r=1: leaf "MOBI"
  // r=2: compressed [r=0, r=1, r=0, r=1] = 0b11101110 (0xEE) -> "Hello MOBIHello MOBI"
  // r=3: leaf "!"
  final phrases = <(Uint8List, bool)>[
    (Uint8List.fromList(utf8.encode('Hello ')), true),
    (Uint8List.fromList(utf8.encode('MOBI')), true),
    (Uint8List.fromList(<int>[0xEE]), false),
    (Uint8List.fromList(utf8.encode('!')), true),
  ];
  final tableBytes = phrases.length * 2;
  final dataBuilder = BytesBuilder();
  final offsets = <int>[];
  for (final (bytes, unpacked) in phrases) {
    offsets.add(tableBytes + dataBuilder.length);
    final blen = (unpacked ? 0x8000 : 0) | bytes.length;
    dataBuilder.add([(blen >> 8) & 0xFF, blen & 0xFF]);
    dataBuilder.add(bytes);
  }
  final phraseData = dataBuilder.takeBytes();
  final cdic = Uint8List(16 + tableBytes + phraseData.length);
  final cdicView = ByteData.sublistView(cdic);
  cdic.setRange(0, 4, ascii.encode('CDIC'));
  cdicView.setUint32(4, 16, Endian.big);
  cdicView.setUint32(8, phrases.length, Endian.big);
  cdicView.setUint32(12, 4, Endian.big);
  for (var i = 0; i < offsets.length; i += 1) {
    cdicView.setUint16(16 + i * 2, offsets[i], Endian.big);
  }
  cdic.setRange(16 + tableBytes, cdic.length, phraseData);

  // Encoded stream: r=2 (011), r=3 (000000000), r=0 (11), r=1 (10)
  // = 0110_0000 0000_1110 = 0x60, 0x0E
  final encodedText = Uint8List.fromList(<int>[0x60, 0x0E]);
  return _buildTestMobi(
    textRecords: [encodedText],
    compression: 17480,
    textLength: 'Hello MOBIHello MOBI!Hello MOBI'.length,
    textEncoding: 65001,
    trailingRecords: [huff, cdic],
    huffRecordOffset: 2,
    huffRecordCount: 2,
  );
}
