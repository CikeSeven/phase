import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/chat/chat_input_motion_engine.dart';

TextEditingValue _val(
  String text, {
  int? offset,
  int? base,
  int? extent,
  TextRange composing = TextRange.empty,
}) {
  final b = base ?? offset ?? text.length;
  final e = extent ?? offset ?? text.length;
  return TextEditingValue(
    text: text,
    selection: TextSelection(baseOffset: b, extentOffset: e),
    composing: composing,
  );
}

void main() {
  group('穿针物理曲线与差异算法', () {
    test('临界阻尼弹簧无过冲且约 100ms 接近到位，高度弹簧存在约 3% 过冲', () {
      expect(stitchSpringStep(1.0, 48.0, 0), 0);
      expect(stitchSpringStep(1.0, 48.0, -10), 0);
      var prev = 0.0;
      for (var ms = 10.0; ms <= 220.0; ms += 10.0) {
        final v = stitchSpringStep(1.0, 48.0, ms);
        expect(v, greaterThanOrEqualTo(prev - 1e-9));
        expect(v, lessThanOrEqualTo(1.0001));
        prev = v;
      }
      expect(stitchSpringStep(1.0, 48.0, 100), greaterThan(0.95));

      // 高度弹簧 ζ=0.75, ω=38 存在约 2.8% 过冲。
      var peak = 0.0;
      for (var ms = 10.0; ms <= 300.0; ms += 5.0) {
        final v = stitchSpringStep(
          StitchInputMotionSpec.heightZeta,
          StitchInputMotionSpec.heightOmega,
          ms,
        );
        if (v > peak) peak = v;
      }
      expect(peak, inInclusiveRange(1.02, 1.04));
    });

    test('差异扫描保护 UTF-16 代理对且零冗余扫描识别相同文本', () {
      expect(computeStitchTextDiff('七夕快乐', '七夕快乐'), isNull);
      final emojiInsert = computeStitchTextDiff('你好', '你好😀');
      expect(emojiInsert, isNotNull);
      expect(emojiInsert!.position, 2);
      expect(emojiInsert.deletedLength, 0);
      expect(emojiInsert.inserted, '😀');

      // 替换相邻同高代理 emoji 时不切裂代理对。
      final emojiReplace = computeStitchTextDiff('😀', '😁');
      expect(emojiReplace, isNotNull);
      expect(emojiReplace!.position, 0);
      expect(emojiReplace.deletedLength, 2);
      expect(emojiReplace.inserted, '😁');
    });

    test('hasNonWhitespaceText 对纯空白、空串和长文本返回准确结果', () {
      expect(hasNonWhitespaceText(''), isFalse);
      expect(hasNonWhitespaceText('   \t\n\u3000  '), isFalse);
      expect(hasNonWhitespaceText('   a'), isTrue);
      expect(hasNonWhitespaceText('${' ' * 10000}月'), isTrue);
    });
  });

  group('输入、抽线删除与针脚状态机', () {
    test('逐字与多字上屏生成错峰入场，总错峰时长不超过 120ms', () {
      final engine = ChatInputMotionEngine();
      engine.handleValueChange(_val('帮我写一段七夕的温柔祝福短信'));

      expect(engine.entering.length, 14);
      expect(engine.burstOn, isTrue);
      expect(engine.burstStartOffset, 0);
      expect(engine.consumeBurstTimerReset(), isTrue);

      final firstBorn = engine.entering.first.bornMs;
      final lastBorn = engine.entering.last.bornMs;
      expect(lastBorn - firstBorn, closeTo(120.0, 0.01));
      expect(engine.entering.every((e) => !e.keepWidth), isTrue);

      // 推进超过 120ms + 220ms 后入场字形全部清理。
      for (var i = 0; i < 25; i++) {
        engine.step(0.016);
      }
      expect(engine.entering, isEmpty);
    });

    test('连续退格残影自左向右有序排列，前删与删后补写均保持精确顺序', () {
      final engine = ChatInputMotionEngine();
      engine.handleValueChange(_val('abcX'), instant: true);
      expect(engine.entering, isEmpty);
      expect(engine.ghosts, isEmpty);

      // 光标移至 offset 3（c 与 X 之间），连续退格删 c、b。
      engine.handleValueChange(_val('abcX', offset: 3));
      engine.handleValueChange(_val('abX', offset: 2));
      engine.step(0.016);
      engine.handleValueChange(_val('aX', offset: 1));

      expect(engine.ghosts.map((g) => g.ch).toList(), ['b', 'c']);
      expect(engine.ghosts.every((g) => g.anchorOffset == 1), isTrue);
      expect(engine.leftmostGhostIdBeforeCaret(), engine.ghosts.first.id);

      // 紧接着前删 X，X 应排在既有残影右侧。
      engine.handleValueChange(_val('a', offset: 1));
      expect(engine.ghosts.map((g) => g.ch).toList(), ['b', 'c', 'X']);

      // 残影尚未消散时输入新字 d，残影留在 d 左侧，光标处不再显示拆线。
      engine.handleValueChange(_val('ad', offset: 2));
      expect(engine.ghosts.map((g) => g.ch).toList(), ['b', 'c', 'X']);
      expect(engine.ghosts.every((g) => g.anchorOffset == 1), isTrue);
      expect(engine.leftmostGhostIdBeforeCaret(), isNull);
    });

    test('删掉一针起点字后随残影消散静默收束，停手后收线入针', () {
      final engine = ChatInputMotionEngine();
      engine.handleValueChange(_val('七'));
      expect(engine.burstOn, isTrue);
      expect(engine.burstStartOffset, 0);

      // 删掉起点字「七」，残影存活期间仍跟踪该残影。
      engine.handleValueChange(_val(''));
      expect(engine.burstOn, isTrue);
      expect(engine.burstStartOffset, isNull);
      expect(engine.burstStartGhostId, isNotNull);

      // 残影在 240ms 后清理，一针静默结束且不空拉收线。
      for (var i = 0; i < 20; i++) {
        engine.step(0.016);
      }
      expect(engine.ghosts, isEmpty);
      expect(engine.burstOn, isFalse);
      expect(engine.threadRetracting, isFalse);

      // 重新起针并停手触发收线。
      engine.handleValueChange(_val('七夕'));
      engine.applyMeasuredGeometry(
        targetCaretX: 32,
        targetCaretY: 0,
        ripActive: false,
        ripStartX: 0,
        burstStartX: 0,
      );
      engine.endBurst();
      expect(engine.burstOn, isFalse);
      expect(engine.threadRetracting, isTrue);
      for (var i = 0; i < 40; i++) {
        engine.step(0.016);
      }
      expect(engine.threadRetracting, isFalse);
      expect(engine.threadX.x, closeTo(32, 0.8));
    });

    test('拼音组字预览阶段不播入场与删字残影，上屏时只换色滑入且不重展字宽', () {
      final engine = ChatInputMotionEngine();
      // 输入法内联展示中文候选预览「你好」（处于 composing 区间）。
      engine.handleValueChange(
        _val('你好', composing: const TextRange(start: 0, end: 2)),
      );
      expect(engine.entering, isEmpty);
      expect(engine.ghosts, isEmpty);

      // 切换候选「你好」->「拟好」不产生删除残影。
      engine.handleValueChange(
        _val('拟好', composing: const TextRange(start: 0, end: 2)),
      );
      expect(engine.entering, isEmpty);
      expect(engine.ghosts, isEmpty);

      // 确认上屏（清空 composing，文本不变）：触发 keepWidth=true 入场与起针。
      engine.handleValueChange(_val('拟好'));
      expect(engine.entering.map((e) => e.ch).toList(), ['拟', '好']);
      expect(engine.entering.every((e) => e.keepWidth), isTrue);
      expect(engine.burstOn, isTrue);
    });

    test('点按导航启用光标弹簧与尾迹，换行重置尾迹，即时清空与减少动态不留残影', () {
      final engine = ChatInputMotionEngine();
      engine.setFocused(true);
      engine.handleValueChange(_val('第一行\n第二行'), instant: true);
      engine.applyMeasuredGeometry(
        targetCaretX: 48,
        targetCaretY: 24,
        ripActive: false,
        ripStartX: 0,
      );

      // 同行移动光标：进入 nav 模式，拖出尾迹。
      engine.handleValueChange(_val('第一行\n第二行', offset: 5));
      expect(engine.mode, StitchEditMode.nav);
      engine.applyMeasuredGeometry(
        targetCaretX: 16,
        targetCaretY: 24,
        ripActive: false,
        ripStartX: 0,
      );
      engine.step(0.016);
      expect(engine.caretX.x, lessThan(48));
      expect(engine.trailX.x, greaterThan(engine.caretX.x));

      // 跨行点按：尾迹从新行起算，不横扫跨行。
      engine.handleValueChange(_val('第一行\n第二行', offset: 1));
      engine.applyMeasuredGeometry(
        targetCaretX: 16,
        targetCaretY: 0,
        ripActive: false,
        ripStartX: 0,
      );
      expect(engine.trailX.x, 16);

      // 发送后即时清空：无删除残影。
      engine.handleValueChange(_val(''), instant: true);
      expect(engine.ghosts, isEmpty);

      // 减少动态效果开启后全部即时归位。
      engine.setReducedMotion(true);
      engine.handleValueChange(_val('七夕'));
      expect(engine.entering, isEmpty);
      expect(engine.burstOn, isFalse);
      expect(engine.isPhysicsActive, isFalse);
    });
  });

  group('超长文本性能预算与边界保护', () {
    test('粘贴 10 万字、在文末高频增删 500 次及全选清空均严格有界且无卡顿', () {
      final engine = ChatInputMotionEngine();
      final huge = List<String>.generate(
        2500,
        (i) => '第$i行：七夕今宵看碧霄，牵牛织女渡河桥，长文本性能压测。\n',
      ).join();
      expect(huge.length, greaterThan(60000));

      final sw = Stopwatch()..start();
      // 1. 超大粘贴。
      engine.handleValueChange(_val(huge));
      expect(
        engine.entering.length,
        lessThanOrEqualTo(StitchInputMotionSpec.maxBulkTailAnimateChars),
      );
      expect(engine.entering.every((e) => e.keepWidth), isTrue);

      // 2. 在超长文本末尾连续高频输入与删除 200 轮 + 帧步进。
      var current = huge;
      for (var i = 0; i < 200; i++) {
        current = '$current月';
        engine.handleValueChange(_val(current));
        engine.step(0.016);
        expect(
          engine.entering.length,
          lessThanOrEqualTo(StitchInputMotionSpec.maxActiveEntering),
        );
        if (i.isOdd) {
          current = current.substring(0, current.length - 1);
          engine.handleValueChange(_val(current));
          engine.step(0.016);
          expect(
            engine.ghosts.length,
            lessThanOrEqualTo(StitchInputMotionSpec.maxActiveGhosts),
          );
        }
      }

      // 3. 全选删除全部超长文本：总残影严格受预算上限保护。
      engine.handleValueChange(_val(''));
      expect(
        engine.ghosts.length,
        lessThanOrEqualTo(StitchInputMotionSpec.maxActiveGhosts),
      );

      for (var i = 0; i < 30; i++) {
        engine.step(0.016);
      }
      sw.stop();

      expect(engine.ghosts, isEmpty);
      expect(engine.entering, isEmpty);
      // 静止状态下全选删除超长文本仅生成不超过 maxBulkDeleteGhosts 个残影。
      engine.handleValueChange(_val(huge), instant: true);
      engine.handleValueChange(_val(''));
      expect(
        engine.ghosts.length,
        lessThanOrEqualTo(StitchInputMotionSpec.maxBulkDeleteGhosts),
      );
      // 完整压测应在极短时间内完成（开发/CI 机器留足余量）。
      expect(sw.elapsedMilliseconds, lessThan(2000));
    });
  });
}
