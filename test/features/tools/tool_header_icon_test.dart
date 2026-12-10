import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/features/tools/tool_header_icon.dart';

Widget _host(Widget child, {bool disableAnimations = false}) => MaterialApp(
  theme: AppTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Center(child: child),
  ),
);

void main() {
  testWidgets('终端类工具执行中画光标循环，结束后回到静态图标', (tester) async {
    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'shell',
          status: ToolCallStatus.executing,
        ),
      ),
    );
    final loop = tester.widget<QiaoyueAnimatedIcon>(
      find.byType(QiaoyueAnimatedIcon),
    );
    expect(loop.motion, same(QiaoyueMotions.terminal));
    expect(tester.hasRunningAnimations, isTrue);

    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'shell',
          status: ToolCallStatus.succeeded,
        ),
      ),
    );
    expect(find.byType(QiaoyueAnimatedIcon), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('记忆写入由执行中转成功时播放一次，历史卡片首次出现不播放', (tester) async {
    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'write_memory',
          status: ToolCallStatus.succeeded,
        ),
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'write_memory',
          status: ToolCallStatus.executing,
        ),
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'write_memory',
          status: ToolCallStatus.succeeded,
        ),
      ),
    );
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
  });

  testWidgets('减少动态效果时执行中也不出帧', (tester) async {
    await tester.pumpWidget(
      _host(
        const ToolHeaderIcon(
          toolName: 'android_shell',
          status: ToolCallStatus.executing,
        ),
        disableAnimations: true,
      ),
    );
    expect(tester.hasRunningAnimations, isFalse);
  });
}
