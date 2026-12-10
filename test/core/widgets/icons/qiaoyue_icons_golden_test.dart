// 图标全集 golden：16 / 20 / 24dp × 素绢 / 墨纸，各一张总览图。
// 更新：flutter test --update-goldens test/core/widgets/icons/qiaoyue_icons_golden_test.dart
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/core/theme/qiaoyue_colors.dart';
import 'package:phase/core/widgets/icons/icons.dart';

/// 允许极少量抗锯齿差异（不同机器的光栅化舍入），超过即视为图形改动。
class _TolerantComparator extends LocalFileComparator {
  _TolerantComparator(super.testFile);

  static const double _tolerance = 0.002;

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final result = await GoldenFileComparator.compareLists(
      imageBytes,
      await getGoldenBytes(golden),
    );
    if (result.passed || result.diffPercent <= _tolerance) {
      result.dispose();
      return true;
    }
    final error = await generateFailureOutput(result, golden, basedir);
    result.dispose();
    throw FlutterError(error);
  }
}

const _columns = 24;

Widget _sheet(ThemeData theme, double size) {
  final cell = size + 12;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    home: Builder(
      builder: (context) => ColoredBox(
        color: context.qy.bg,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: const ValueKey('sheet'),
            child: ColoredBox(
              color: context.qy.bg,
              child: SizedBox(
                width: cell * _columns,
                child: Wrap(
                  children: [
                    for (final icon in QiaoyueIcons.values)
                      SizedBox.square(
                        dimension: cell,
                        child: Center(
                          child: QiaoyueIcon(
                            icon,
                            size: size,
                            color: context.qy.ink,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    final current = goldenFileComparator;
    if (current is LocalFileComparator) {
      goldenFileComparator = _TolerantComparator(
        Uri.parse('${current.basedir}qiaoyue_icons_golden_test.dart'),
      );
    }
  });

  for (final (name, theme) in [
    ('light', AppTheme.light()),
    ('dark', AppTheme.dark()),
  ]) {
    for (final size in const [16.0, 20.0, 24.0]) {
      testWidgets('图标全集在 ${size.toInt()}dp · $name 下与 golden 一致', (
        tester,
      ) async {
        final cell = size + 12;
        final rows = (QiaoyueIcons.values.length / _columns).ceil();
        tester.view.physicalSize = Size(cell * _columns, cell * rows);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_sheet(theme, size));
        await expectLater(
          find.byKey(const ValueKey('sheet')),
          matchesGoldenFile(
            'goldens/qiaoyue_icons_${name}_${size.toInt()}.png',
          ),
        );
      });
    }
  }
}
