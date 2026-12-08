import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/features/chat/document_extractor.dart';

/// 文档抽取：PDF 用真实生成的 PDF，DOCX 用真实 ZIP 结构。
void main() {
  const extractor = DocumentExtractor();
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('phase_extract');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<String> write(String name, List<int> bytes) async {
    final file = File(p.join(temp.path, name));
    await file.writeAsBytes(bytes);
    return file.path;
  }

  /// 生成一份最小标准 PDF 1.4 字节流（零第三方 PDF 写库依赖）。
  List<int> buildPdf(String text) {
    final escaped = text
        .replaceAll(r'\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    final stream = 'BT /F1 14 Tf 50 700 Td ($escaped) Tj ET';
    final objects = <String>[
      '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
      '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
      '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
          '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n',
      '4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n',
      '5 0 obj\n<< /Length ${stream.length} >>\nstream\n$stream\nendstream\nendobj\n',
    ];
    final buf = StringBuffer('%PDF-1.4\n');
    final offsets = <int>[0];
    for (final obj in objects) {
      offsets.add(buf.length);
      buf.write(obj);
    }
    final xrefPos = buf.length;
    buf.writeln('xref');
    buf.writeln('0 ${objects.length + 1}');
    buf.writeln('0000000000 65535 f ');
    for (var i = 1; i < offsets.length; i++) {
      buf.writeln('${offsets[i].toString().padLeft(10, '0')} 00000 n ');
    }
    buf.writeln('trailer');
    buf.writeln('<< /Size ${objects.length + 1} /Root 1 0 R >>');
    buf.writeln('startxref');
    buf.writeln('$xrefPos');
    buf.writeln('%%EOF');
    return utf8.encode(buf.toString());
  }

  /// 生成一份最小 DOCX：ZIP 里放 word/document.xml。
  List<int> buildDocx(String xmlBody) {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string(
          'word/document.xml',
          '<?xml version="1.0" encoding="UTF-8"?>'
              '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
              '<w:body>$xmlBody</w:body></w:document>',
        ),
      );
    return ZipEncoder().encode(archive);
  }

  test('PDF：抽取正文文字', () async {
    final path = await write('sample.pdf', buildPdf('Hello PDF extraction'));
    final result = await extractor.extract(path: path, extension: 'pdf');
    expect(result.text, contains('Hello PDF extraction'));
    expect(result.truncated, isFalse);
  });

  test('DOCX：按段落顺序取文字，保留制表与换行', () async {
    final path = await write(
      'sample.docx',
      buildDocx(
        '<w:p><w:r><w:t>第一段</w:t></w:r></w:p>'
        '<w:p><w:r><w:t>第二段</w:t></w:r><w:r><w:tab/><w:t>制表后</w:t></w:r></w:p>'
        '<w:p><w:r><w:t>结论</w:t></w:r><w:r><w:br/><w:t>换行内</w:t></w:r></w:p>',
      ),
    );
    final result = await extractor.extract(path: path, extension: 'docx');

    expect(result.text.indexOf('第一段'), lessThan(result.text.indexOf('第二段')));
    expect(result.text.indexOf('第二段'), lessThan(result.text.indexOf('结论')));
    expect(result.text, contains('第二段\t制表后'));
    expect(result.text, contains('结论\n换行内'));
    // 段落与 <w:br/> 均保留换行。
    expect(
      result.text.split('\n').where((line) => line.trim().isNotEmpty),
      hasLength(4),
    );
  });

  test('DOCX：转义字符按原文还原', () async {
    final path = await write(
      'escape.docx',
      buildDocx(
        '<w:p><w:r><w:t>a &lt; b &amp;&amp; c &gt; d</w:t></w:r></w:p>',
      ),
    );
    final result = await extractor.extract(path: path, extension: 'docx');
    expect(result.text.trim(), 'a < b && c > d');
  });

  test('没有可提取文字时明确报错（扫描件需要 OCR）', () async {
    final path = await write(
      'empty.docx',
      buildDocx('<w:p><w:r><w:t></w:t></w:r></w:p>'),
    );
    await expectLater(
      extractor.extract(path: path, extension: 'docx'),
      throwsA(
        isA<DocumentExtractionException>().having(
          (error) => error.reason,
          'reason',
          contains('OCR'),
        ),
      ),
    );
  });

  test('文件不是有效文档时给出解析失败原因', () async {
    final path = await write('broken.docx', Uint8List.fromList([1, 2, 3, 4]));
    await expectLater(
      extractor.extract(path: path, extension: 'docx'),
      throwsA(isA<DocumentExtractionException>()),
    );
  });

  test('文件缺失时报「不可读」，不抛裸异常', () async {
    await expectLater(
      extractor.extract(
        path: p.join(temp.path, 'missing.pdf'),
        extension: 'pdf',
      ),
      throwsA(
        isA<DocumentExtractionException>().having(
          (error) => error.reason,
          'reason',
          contains('不可读'),
        ),
      ),
    );
  });

  test('超长文本按上限截断并标记', () async {
    // 生成超过上限的正文（上限见 DocumentExtractor.maxCharacters）。
    final long = '这是一段很长的正文。' * 25000;
    final path = await write(
      'long.docx',
      buildDocx('<w:p><w:r><w:t>$long</w:t></w:r></w:p>'),
    );
    final result = await extractor.extract(path: path, extension: 'docx');

    expect(result.truncated, isTrue);
    expect(result.text.length, DocumentExtractor.maxCharacters);
  });

  test('支持的扩展名覆盖 PDF/DOCX/XLSX/PPTX/EPUB', () {
    expect(DocumentExtractor.supports('pdf'), isTrue);
    expect(DocumentExtractor.supports('DOCX'), isTrue);
    expect(DocumentExtractor.supports('xlsx'), isTrue);
    expect(DocumentExtractor.supports('PPTX'), isTrue);
    expect(DocumentExtractor.supports('epub'), isTrue);
    expect(DocumentExtractor.supports('txt'), isFalse);
    expect(DocumentExtractor.supports('png'), isFalse);
  });

  test('XLSX / PPTX / EPUB 抽取正文正常', () async {
    final xlsxArchive = Archive()
      ..addFile(
        ArchiveFile.string(
          'xl/sharedStrings.xml',
          '<sst><si><t>阶段</t></si><si><t>耗时</t></si></sst>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'xl/worksheets/sheet1.xml',
          '<worksheet><sheetData><row><c t="s"><v>0</v></c><c t="s"><v>1</v></c></row>'
              '<row><c><v>1.6</v></c></row></sheetData></worksheet>',
        ),
      );
    final xlsxPath = await write('data.xlsx', ZipEncoder().encode(xlsxArchive));
    final xlsxRes = await extractor.extract(path: xlsxPath, extension: 'xlsx');
    expect(xlsxRes.text, contains('阶段\t耗时'));
    expect(xlsxRes.text, contains('1.6'));

    final pptxArchive = Archive()
      ..addFile(
        ArchiveFile.string(
          'ppt/slides/slide1.xml',
          '<p:sld><a:p><a:r><a:t>架构评审</a:t></a:r></a:p></p:sld>',
        ),
      );
    final pptxPath = await write('deck.pptx', ZipEncoder().encode(pptxArchive));
    final pptxRes = await extractor.extract(path: pptxPath, extension: 'pptx');
    expect(pptxRes.text, contains('架构评审'));

    final epubArchive = Archive()
      ..addFile(
        ArchiveFile.string(
          'META-INF/container.xml',
          '<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'OEBPS/content.opf',
          '<package><manifest><item id="c1" href="ch1.xhtml"/></manifest>'
              '<spine><itemref idref="c1"/></spine></package>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'OEBPS/ch1.xhtml',
          '<html><body><h1>第一章</h1><p>巧月架构</p><script>evil()</script></body></html>',
        ),
      );
    final epubPath = await write('book.epub', ZipEncoder().encode(epubArchive));
    final epubRes = await extractor.extract(path: epubPath, extension: 'epub');
    expect(epubRes.text, contains('第一章'));
    expect(epubRes.text, contains('巧月架构'));
    expect(epubRes.text, isNot(contains('evil')));
  });
}
