import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/execution/message_notification_formatter.dart';

void main() {
  group('MessageNotificationFormatter', () {
    test('进行中单行预览清洗常见 Markdown 符号并保留标识符下划线', () {
      const raw = '''
### 通知方案
- **第一点**：移除 `相月任务执行中`，保留 snake_case_name
- 查看 [ExecutionService.kt](file:///a/b/ExecutionService.kt)
> 引用内容 ![图片](https://example.com/a.png)
''';
      expect(
        MessageNotificationFormatter.ongoingSingleLine(raw),
        '通知方案 第一点：移除 相月任务执行中，保留 snake_case_name 查看 ExecutionService.kt 引用内容 图片',
      );
    });

    test('进行中单行预览在无有效正文或仅空白符号时返回 null 以保持消息生成中', () {
      expect(
        MessageNotificationFormatter.ongoingSingleLine('   \n\t '),
        isNull,
      );
      expect(
        MessageNotificationFormatter.ongoingSingleLine('```dart\n```'),
        isNull,
      );
      expect(MessageNotificationFormatter.ongoingSingleLine('**'), isNull);
      expect(
        MessageNotificationFormatter.ongoingSingleLine(
          '![](https://a.test/x.png)',
        ),
        isNull,
      );
    });

    test('进行中单行预览超长时按完整字符从头截断且不撕裂 Emoji 代理对', () {
      final raw = '${'😀' * 130}后续';
      final result = MessageNotificationFormatter.ongoingSingleLine(raw)!;
      expect(result.endsWith('…'), isTrue);
      // 120 个 emoji + 省略号
      expect(
        result.runes.length,
        MessageNotificationFormatter.ongoingMaxChars + 1,
      );
    });

    test('后台完成两行预览保留最多两段并兜底无正文回复', () {
      expect(
        MessageNotificationFormatter.twoLinePreview(''),
        MessageNotificationFormatter.completedFallback,
      );
      expect(
        MessageNotificationFormatter.twoLinePreview('第一行摘要\n第二行补充'),
        '第一行摘要\n第二行补充',
      );
      expect(
        MessageNotificationFormatter.twoLinePreview('第一行\n第二行\n第三行'),
        '第一行\n第二行…',
      );
    });

    test('首段已超出单行视觉宽度时不拼接第二段，避免弹出通知溢出三行', () {
      const longFirst = '这一段首行内容非常长，已经明显超过了手机通知栏单行可容纳的字数上限，折行后会自然占满两行。';
      final result = MessageNotificationFormatter.twoLinePreview(
        '$longFirst\n第二段不应拼接',
      );
      expect(result.contains('\n'), isFalse);
      expect(result.contains('第二段'), isFalse);
      expect(result.endsWith('…'), isTrue);
    });

    test('重试失败与最终失败正文分别按两行格式收口', () {
      expect(
        MessageNotificationFormatter.failureBody('请求超时（504）', retrying: true),
        '请求超时（504）\n正在自动重试',
      );
      expect(
        MessageNotificationFormatter.failureBody('', retrying: false),
        MessageNotificationFormatter.failedFallback,
      );
    });

    test('会话标题为空时回退新对话', () {
      expect(MessageNotificationFormatter.conversationTitle('   '), '新对话');
      expect(
        MessageNotificationFormatter.conversationTitle('  消息通知\n重构  '),
        '消息通知 重构',
      );
    });
  });
}
