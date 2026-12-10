import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/widgets/app_expansion.dart';
import 'package:phase/features/chat/choreography_primitives.dart';

const _bodyKey = ValueKey('collapsible-under-test');
const _contentHeight = 200.0;

Widget _content(BuildContext context) =>
    const SizedBox(height: _contentHeight, child: Text('详情'));

Widget _harness(Widget child, {bool reduceMotion = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: Align(alignment: Alignment.topCenter, child: child),
    ),
  ),
);

Widget _toolBody({required bool expanded, bool reduceMotion = false}) =>
    _harness(
      QiaoyueCollapsible.toolBody(
        key: _bodyKey,
        expanded: expanded,
        builder: _content,
      ),
      reduceMotion: reduceMotion,
    );

double _height(WidgetTester tester) =>
    tester.getSize(find.byKey(_bodyKey)).height;

void main() {
  group('QiaoyueCollapsible', () {
    testWidgets('展开起手即长出，收起同样起手即收并在约 120ms 内基本合拢', (tester) async {
      await tester.pumpWidget(_toolBody(expanded: false));
      expect(_height(tester), 0);

      await tester.pumpWidget(_toolBody(expanded: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_height(tester), greaterThan(_contentHeight * 0.4));
      await tester.pumpAndSettle();
      expect(_height(tester), _contentHeight);

      await tester.pumpWidget(_toolBody(expanded: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // 倒放减速曲线时此刻仍接近满高；正向套用临界弹簧应已收掉约一半。
      expect(_height(tester), lessThan(_contentHeight * 0.6));
      await tester.pump(const Duration(milliseconds: 70));
      expect(_height(tester), lessThan(_contentHeight * 0.15));

      await tester.pumpAndSettle();
      expect(_height(tester), 0);
      expect(find.text('详情'), findsNothing);
    });

    testWidgets('展开尾段中途收起仍立即响应，往返切换高度连续不跳变', (tester) async {
      await tester.pumpWidget(_toolBody(expanded: false));
      await tester.pumpWidget(_toolBody(expanded: true));
      await tester.pump();
      // 360ms 动画进行到 250ms：视觉上已近满高，但控制器仍处于展开中。
      await tester.pump(const Duration(milliseconds: 250));
      final nearlyOpen = _height(tester);
      expect(nearlyOpen, greaterThan(_contentHeight * 0.98));

      await tester.pumpWidget(_toolBody(expanded: false));
      await tester.pump();
      expect(_height(tester), closeTo(nearlyOpen, 1));
      await tester.pump(const Duration(milliseconds: 50));
      final midCollapse = _height(tester);
      expect(midCollapse, lessThan(nearlyOpen * 0.6));
      expect(midCollapse, greaterThan(0));

      await tester.pumpWidget(_toolBody(expanded: true));
      await tester.pump();
      expect(_height(tester), closeTo(midCollapse, 1));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_height(tester), greaterThan(midCollapse));

      await tester.pumpAndSettle();
      expect(_height(tester), _contentHeight);
    });

    testWidgets('减少动画时收起与展开直接到位', (tester) async {
      await tester.pumpWidget(_toolBody(expanded: true, reduceMotion: true));
      expect(_height(tester), _contentHeight);

      await tester.pumpWidget(_toolBody(expanded: false, reduceMotion: true));
      await tester.pump();
      expect(_height(tester), 0);
      expect(find.text('详情'), findsNothing);
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('rollingRow 首次以收起态挂载时仅在 notifyIfMountedCollapsed 为真时补发回调', (
      tester,
    ) async {
      for (final reduceMotion in const [false, true]) {
        var silentCalls = 0;
        var notifiedCalls = 0;

        await tester.pumpWidget(
          _harness(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                QiaoyueCollapsible.rollingRow(
                  key: ValueKey('silent-$reduceMotion'),
                  expanded: false,
                  onCollapsed: () => silentCalls++,
                  builder: _content,
                ),
                QiaoyueCollapsible.rollingRow(
                  key: ValueKey('notify-$reduceMotion'),
                  expanded: false,
                  notifyIfMountedCollapsed: true,
                  onCollapsed: () => notifiedCalls++,
                  builder: _content,
                ),
              ],
            ),
            reduceMotion: reduceMotion,
          ),
        );
        await tester.pump();

        expect(silentCalls, 0);
        expect(notifiedCalls, 1);
      }
    });

    testWidgets('animateOnMount 尚未起帧就被切回收起态时仍能正常回调 onCollapsed', (
      tester,
    ) async {
      var collapsedCalls = 0;
      const key = ValueKey('animate-on-mount-zero-collapse');
      await tester.pumpWidget(
        _harness(
          QiaoyueCollapsible.rollingRow(
            key: key,
            expanded: true,
            animateOnMount: true,
            collapseDelay: Duration.zero,
            onCollapsed: () => collapsedCalls++,
            builder: _content,
          ),
        ),
      );
      await tester.pumpWidget(
        _harness(
          QiaoyueCollapsible.rollingRow(
            key: key,
            expanded: false,
            animateOnMount: true,
            collapseDelay: Duration.zero,
            onCollapsed: () => collapsedCalls++,
            builder: _content,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(collapsedCalls, 1);
    });
  });

  group('AppExpansionBody', () {
    Widget body({required bool expanded}) => _harness(
      AppExpansionBody(key: _bodyKey, expanded: expanded, builder: _content),
    );

    testWidgets('收起起手即收，不倒放减速曲线', (tester) async {
      await tester.pumpWidget(body(expanded: true));
      expect(_height(tester), _contentHeight);

      await tester.pumpWidget(body(expanded: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(_height(tester), lessThan(_contentHeight * 0.6));

      await tester.pumpAndSettle();
      expect(find.text('详情'), findsNothing);
    });
  });
}
