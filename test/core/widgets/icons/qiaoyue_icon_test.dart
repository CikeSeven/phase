import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/core/widgets/icons/qiaoyue_animated_icon.dart';
import 'package:phase/core/widgets/icons/qiaoyue_icon.dart';
import 'package:phase/core/widgets/icons/qiaoyue_icon_data.dart';
import 'package:phase/core/widgets/icons/qiaoyue_motion_data.dart';

Widget _host(Widget child, {bool disableAnimations = false}) => MaterialApp(
  theme: AppTheme.light(),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Center(child: child),
  ),
);

QiaoyueMotionPainter _motionPainter(WidgetTester tester) {
  final paint = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byType(QiaoyueAnimatedIcon),
      matching: find.byType(CustomPaint),
    ),
  );
  return paint.painter! as QiaoyueMotionPainter;
}

void main() {
  group('图标数据', () {
    test('每枚图标的路径都能解码且落在 24 网格内', () {
      for (final icon in QiaoyueIcons.values) {
        for (final path in [icon.strokePath, icon.knotPath, icon.fillPath]) {
          final bounds = path.getBounds();
          if (bounds.isEmpty) continue;
          expect(
            bounds.left >= -0.01 &&
                bounds.top >= -0.01 &&
                bounds.right <= 24.01 &&
                bounds.bottom <= 24.01,
            isTrue,
            reason: '${icon.name} 越出网格：$bounds',
          );
        }
      }
    });

    test('未知操作码直接报错，不静默画出残缺图形', () {
      expect(() => decodeQiaoyuePath(const [9, 1, 1]), throwsStateError);
    });
  });

  group('文件格式图标', () {
    test('按完整文件名、最长后缀、末段后缀依次匹配', () {
      expect(qiaoyueFileIcon('Dockerfile'), same(QiaoyueIcons.fileContainer));
      expect(qiaoyueFileIcon('package-lock.json'), same(QiaoyueIcons.fileLock));
      expect(qiaoyueFileIcon('build.gradle.kts'), same(QiaoyueIcons.fileBuild));
      expect(qiaoyueFileIcon('main.KT'), same(QiaoyueIcons.fileKotlin));
      expect(qiaoyueFileIcon('app.py'), same(QiaoyueIcons.filePython));
      expect(qiaoyueFileIcon('backup.tar.gz'), same(QiaoyueIcons.fileArchive));
      expect(qiaoyueFileIcon('README.md'), same(QiaoyueIcons.fileMarkdown));
    });

    test('环境变量变体、未知后缀与目录走各自的回落', () {
      expect(qiaoyueFileIcon('.env.local'), same(QiaoyueIcons.fileSecret));
      expect(qiaoyueFileIcon('notes.unknownext'), same(QiaoyueIcons.file));
      expect(qiaoyueFileIcon('LICENSE'), same(QiaoyueIcons.file));
      expect(
        qiaoyueFileIcon('src', isDirectory: true),
        same(QiaoyueIcons.folder),
      );
    });
  });

  group('QiaoyueIcon', () {
    testWidgets('缺省尺寸与颜色取 IconTheme，激活态只把结换成茜色', (tester) async {
      await tester.pumpWidget(
        _host(
          const IconTheme(
            data: IconThemeData(size: 18, color: Color(0xFF123456)),
            child: QiaoyueIcon(QiaoyueIcons.terminal, active: true),
          ),
        ),
      );
      expect(tester.getSize(find.byType(QiaoyueIcon)), const Size(18, 18));
      final painter =
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byType(QiaoyueIcon),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as QiaoyueIconPainter;
      final context = tester.element(find.byType(QiaoyueIcon));
      expect(painter.color, const Color(0xFF123456));
      expect(painter.knotColor, context.qy.accent);
      expect(painter.strokeWidth, 1.5);
    });

    testWidgets('16dp 及以下线宽补到 1.75', (tester) async {
      await tester.pumpWidget(
        _host(const QiaoyueIcon(QiaoyueIcons.copy, size: 16)),
      );
      final painter =
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byType(QiaoyueIcon),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as QiaoyueIconPainter;
      expect(painter.strokeWidth, 1.75);
    });
  });

  group('动效曲线', () {
    test('弹簧每段都准确落在终值，轻弹有过冲', () {
      for (final curve in QiaoyueCurveKind.values) {
        expect(qiaoyueEase(curve, 0, 0.24), closeTo(0, 1e-9));
        expect(qiaoyueEase(curve, 1, 0.24), closeTo(1, 1e-9));
      }
      final peak = [
        for (var i = 0; i <= 100; i++)
          qiaoyueEase(QiaoyueCurveKind.pop, i / 100, 0.24),
      ].reduce((a, b) => a > b ? a : b);
      expect(peak, greaterThan(1.05));
    });

    test('关键帧在首帧前保持首值、末帧后保持末值', () {
      const track = QiaoyueTrack(QiaoyueTrackProperty.opacity, [
        QiaoyueKeyframe(100, 0),
        QiaoyueKeyframe(200, 1),
      ]);
      expect(track.valueAt(0), 0);
      expect(track.valueAt(150), closeTo(0.5, 1e-9));
      expect(track.valueAt(400), 1);
    });
  });

  group('QiaoyueAnimatedIcon', () {
    testWidgets('触发型首次构建不播放，trigger 变化后播放，末帧即静态图标时回到静态绘制', (tester) async {
      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(QiaoyueMotions.copy, trigger: 0),
        ),
      );
      expect(_motionPainter(tester).time.value, isNull);
      expect(tester.hasRunningAnimations, isFalse);

      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(QiaoyueMotions.copy, trigger: 1),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(_motionPainter(tester).time.value, closeTo(200, 20));
      await tester.pumpAndSettle();
      expect(_motionPainter(tester).time.value, isNull);
    });

    testWidgets('静态图标另有所指时停在末帧，静态图标复原后回到静态；trigger 变 null 不播放', (tester) async {
      Widget copyButton({required bool copied}) => _host(
        QiaoyueAnimatedIcon.trigger(
          QiaoyueMotions.copy,
          trigger: copied ? true : null,
          icon: copied ? QiaoyueIcons.confirm : QiaoyueIcons.copy,
        ),
      );
      await tester.pumpWidget(copyButton(copied: false));
      await tester.pumpWidget(copyButton(copied: true));
      await tester.pumpAndSettle();
      expect(
        _motionPainter(tester).time.value,
        QiaoyueMotions.copy.durationMs.toDouble(),
      );

      await tester.pumpWidget(copyButton(copied: false));
      expect(tester.hasRunningAnimations, isFalse);
      expect(_motionPainter(tester).time.value, isNull);
      expect(_motionPainter(tester).restIcon, same(QiaoyueIcons.copy));
    });

    testWidgets('playOnMount 首次出现即播放，减少动态效果时只画静态图标', (tester) async {
      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(
            QiaoyueMotions.success,
            trigger: null,
            playOnMount: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(_motionPainter(tester).time.value, closeTo(100, 20));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(
            QiaoyueMotions.success,
            trigger: null,
            playOnMount: true,
          ),
          disableAnimations: true,
        ),
      );
      expect(tester.hasRunningAnimations, isFalse);
      expect(_motionPainter(tester).time.value, isNull);
    });

    testWidgets('减少动态效果时触发也不播放，始终画静态图标', (tester) async {
      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(QiaoyueMotions.success, trigger: 0),
          disableAnimations: true,
        ),
      );
      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.trigger(QiaoyueMotions.success, trigger: 1),
          disableAnimations: true,
        ),
      );
      expect(tester.hasRunningAnimations, isFalse);
      expect(_motionPainter(tester).time.value, isNull);
    });

    testWidgets('循环型按周期取相位，减少动态效果时不出帧', (tester) async {
      await tester.pumpWidget(
        _host(const QiaoyueAnimatedIcon.loop(QiaoyueMotions.running)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      final phase = _motionPainter(tester).time.value!;
      expect(phase, inInclusiveRange(0, QiaoyueMotions.running.durationMs));
      expect(tester.hasRunningAnimations, isTrue);

      await tester.pumpWidget(
        _host(
          const QiaoyueAnimatedIcon.loop(QiaoyueMotions.running),
          disableAnimations: true,
        ),
      );
      expect(tester.hasRunningAnimations, isFalse);
      expect(_motionPainter(tester).time.value, isNull);
    });
  });
}
