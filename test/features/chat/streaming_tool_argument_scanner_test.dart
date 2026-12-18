import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/chat/streaming_tool_argument_scanner.dart';
import 'package:phase/features/chat/streaming_tool_call.dart';

void main() {
  group('StreamingToolArgumentScanner 增量解析', () {
    test('write_file 跨分片截断键名与转义序列，准确统计行数并保留固定尾部预览窗口', () {
      final scanner = StreamingToolArgumentScanner();
      // 故意在键名、\n、\" 和 \u4e2d 处切分片段。
      final chunks = [
        '{"descrip',
        'tion": "写入配置',
        '文件", "pa',
        'th": "lib/config.dart", "con',
        'tent": "line 1\\',
        'nline 2 \\"',
        'quoted\\" \\u4e',
        '2d文\\n',
      ];
      for (final chunk in chunks) {
        scanner.addFragment(chunk);
      }

      var preview = scanner.snapshot(toolName: 'write_file', isMcp: false);
      expect(preview.description, '写入配置文件');
      expect(preview.target, 'lib/config.dart');
      expect(preview.lineCount, 3);
      expect(preview.previewText, 'line 1\nline 2 "quoted" 中文\n');

      // 继续追加 40 行，验证行数持续累计且尾部预览窗口受限于固定行数。
      for (var i = 3; i <= 42; i++) {
        scanner.addFragment('line $i\\n');
      }
      scanner.addFragment('tail"}');

      preview = scanner.snapshot(toolName: 'write_file', isMcp: false);
      expect(preview.lineCount, 43);
      expect(preview.previewText, isNot(contains('line 1\n')));
      expect(preview.previewText, contains('line 42\ntail'));
      expect(preview.previewText.split('\n').length, lessThanOrEqualTo(30));
    });

    test('JSON 键乱序（先 content 后 path/description）仍能实时计行并在末尾补齐摘要', () {
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment('{"content":"a\\nb\\nc\\nd"');

      var preview = scanner.snapshot(toolName: 'write_file', isMcp: false);
      expect(preview.description, isNull);
      expect(preview.target, isNull);
      expect(preview.lineCount, 4);
      expect(preview.previewText, 'a\nb\nc\nd');

      scanner.addFragment(',"path":"lib/main.dart","description":"重写入口文件"}');
      preview = scanner.snapshot(toolName: 'write_file', isMcp: false);
      expect(preview.description, '重写入口文件');
      expect(preview.target, 'lib/main.dart');
      expect(preview.lineCount, 4);
    });

    test('edit_file 在 oldText 阶段提供备选预览，进入 newText 后切为新代码行数与预览', () {
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment(
        '{"description":"调整日志格式","path":"lib/logger.dart","edits":[{"oldText":"old1\\nold2"',
      );

      var preview = scanner.snapshot(toolName: 'edit_file', isMcp: false);
      expect(preview.description, '调整日志格式');
      expect(preview.target, 'lib/logger.dart');
      expect(preview.lineCount, 2);
      expect(preview.previewText, 'old1\nold2');

      scanner.addFragment(
        ',"newText":"new1\\nnew2\\nnew3"},{"oldText":"x","newText":"y1\\ny2"}]}',
      );
      preview = scanner.snapshot(toolName: 'edit_file', isMcp: false);
      expect(preview.lineCount, 5);
      expect(preview.previewText, 'new1\nnew2\nnew3\ny1\ny2');
    });

    test('shell 等命令类工具仅提取 description，不暴露 target 且不计行数', () {
      final scanner = StreamingToolArgumentScanner();
      scanner.addFragment(
        '{"description":"运行单测","command":"echo 1\\necho 2\\necho 3\\necho 4"}',
      );

      final preview = scanner.snapshot(toolName: 'shell', isMcp: false);
      expect(preview.description, '运行单测');
      expect(preview.target, isNull);
      expect(preview.lineCount, 0);
      expect(preview.previewText, isEmpty);
      expect(
        StreamingToolCall.formatProgressMetric(
          toolName: 'shell',
          lineCount: 99,
          charCount: 99,
          rawBytes: 4096,
        ),
        isNull,
      );
    });

    test('自然语言长文本与其它工具按量纲输出字数或字节数', () {
      final memoryScanner = StreamingToolArgumentScanner()
        ..addFragment(
          '{"description":"记录偏好","scope":"global","content":"用户偏好简体中文"}',
        );
      final memory = memoryScanner.snapshot(
        toolName: 'write_memory',
        isMcp: false,
      );
      expect(memory.charCount, 8);
      expect(
        StreamingToolCall.formatProgressMetric(
          toolName: 'write_memory',
          lineCount: memory.lineCount,
          charCount: memory.charCount,
          rawBytes: memory.rawBytes,
        ),
        '8 字',
      );

      final httpShort = StreamingToolArgumentScanner()
        ..addFragment('{"method":"GET","url":"https://example.com"}');
      final shortPreview = httpShort.snapshot(
        toolName: 'http_request',
        isMcp: false,
      );
      expect(shortPreview.target, 'GET https://example.com');
      expect(
        StreamingToolCall.formatProgressMetric(
          toolName: 'http_request',
          lineCount: 0,
          charCount: 0,
          rawBytes: shortPreview.rawBytes,
        ),
        isNull,
      );

      final httpLong = StreamingToolArgumentScanner()
        ..addFragment('{"url":"https://example.com","body":"${'a' * 2048}"}');
      final longPreview = httpLong.snapshot(
        toolName: 'http_request',
        isMcp: false,
      );
      expect(
        StreamingToolCall.formatProgressMetric(
          toolName: 'http_request',
          lineCount: 0,
          charCount: 0,
          rawBytes: longPreview.rawBytes,
        ),
        endsWith(' KB'),
      );
    });

    test('MCP 工具不把业务 description 字段解释为卡片目的标题', () {
      final scanner = StreamingToolArgumentScanner()
        ..addFragment('{"description":"Issue body text","path":"/repo"}');
      final preview = scanner.snapshot(
        toolName: 'mcp_github_create_issue',
        isMcp: true,
      );
      expect(preview.description, isNull);
      expect(preview.target, isNull);
    });

    test('畸形转义与未闭合 JSON 片段不抛异常', () {
      final scanner = StreamingToolArgumentScanner();
      expect(() {
        scanner.addFragment('{"path":"a\\uZZZZ","content":"abc\\');
        scanner.snapshot(toolName: 'write_file', isMcp: false);
      }, returnsNormally);
    });

    test('记忆与跨会话工具在流式阶段统一脱敏且不暴露未收口正文中的凭据', () {
      final updateScanner = StreamingToolArgumentScanner()
        ..addFragment(
          '{"id":"m1","expectedRevision":1,"content":"调用 https://alice:s3cr3t@api.example.com/v1?token=tok_123456 与 Bearer raw_secret_token',
        );
      final updateSnap = updateScanner.snapshot(
        toolName: 'update_memory',
        isMcp: false,
      );
      expect(updateSnap.charCount, greaterThan(10));
      expect(updateSnap.previewText, isEmpty);

      final writeScanner = StreamingToolArgumentScanner()
        ..addFragment('{"scope":"global","content":"sk-1234567890abcdef');
      final writeSnap = writeScanner.snapshot(
        toolName: 'write_memory',
        isMcp: false,
      );
      expect(writeSnap.charCount, greaterThan(0));
      expect(writeSnap.previewText, isEmpty);

      final searchStreaming = StreamingToolArgumentScanner()
        ..addFragment('{"query":"https://u:p@host.test/x?token=sec');
      final unclosedTarget = searchStreaming.snapshot(
        toolName: 'search_history',
        isMcp: false,
      );
      expect(unclosedTarget.target, isNull);

      searchStreaming.addFragment('ret_999"}');
      final closedTarget = searchStreaming.snapshot(
        toolName: 'search_history',
        isMcp: false,
      );
      expect(closedTarget.target, isNotNull);
      expect(closedTarget.target, isNot(contains('secret_999')));
      expect(closedTarget.target, isNot(contains('u:p')));
    });
  });
}
