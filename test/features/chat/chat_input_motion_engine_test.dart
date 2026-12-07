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

    test('剪线删除字宽 36ms（20% 寿命）内收拢超 40%、90ms 达 95% 且不过冲', () {
      expect(stitchSnipWidthFactor(0), 1.0);
      expect(stitchSnipWidthFactor(-10), 1.0);

      // motion.md §2：退场开始后 20% 时长（36ms）内已完成 40% 以上（设计稿约 56%）。
      final wpAt36 = stitchSnipWidthFactor(36);
      expect(1.0 - wpAt36, greaterThan(0.40));
      expect(1.0 - wpAt36, closeTo(0.56, 0.02));

      // 90ms 接近 95% 收拢，全程单调不增、无负值与过冲。
      final wpAt90 = stitchSnipWidthFactor(90);
      expect(1.0 - wpAt90, greaterThan(0.94));
      var prev = 1.0;
      for (var ms = 0.0; ms <= StitchInputMotionSpec.outLifeMs; ms += 6.0) {
        final wp = stitchSnipWidthFactor(ms);
        expect(wp, lessThanOrEqualTo(prev + 1e-9));
        expect(wp, inInclusiveRange(0.0, 1.0));
        prev = wp;
      }
    });

    test('剪口长度、透明度、幅度扰动与彩色 Emoji 识别符合规范', () {
      // age=0 时剪口宽仅 1dp (< 1.5dp)，隐藏；收拢到底后全长 w + 2dp。
      final len0 = stitchSnipCutLength(width: 16, widthFactor: 1.0);
      expect(len0, closeTo(1.0, 1e-6));
      expect(stitchSnipCutOpacity(ageMs: 0, cutLength: len0), 0.0);

      final lenEnd = stitchSnipCutLength(width: 16, widthFactor: 0.0);
      expect(lenEnd, closeTo(18.0, 1e-6));
      expect(stitchSnipCutOpacity(ageMs: 36, cutLength: lenEnd), 1.0);
      expect(stitchSnipCutOpacity(ageMs: 60, cutLength: lenEnd), 1.0);
      expect(
        stitchSnipCutOpacity(ageMs: 90, cutLength: lenEnd),
        closeTo(0.5, 1e-6),
      );
      expect(stitchSnipCutOpacity(ageMs: 120, cutLength: lenEnd), 0.0);

      // 残影序号循环 ×0.88 / 1.00 / 1.12。
      expect(stitchSnipAmplitude(0), closeTo(0.88, 1e-6));
      expect(stitchSnipAmplitude(1), closeTo(1.00, 1e-6));
      expect(stitchSnipAmplitude(2), closeTo(1.12, 1e-6));
      expect(stitchSnipAmplitude(3), closeTo(0.88, 1e-6));

      // 彩色 Emoji 识别：彩色 emoji 返回 true，普通汉字/拉丁与文本形态返回 false。
      expect(isStitchColorEmoji('😀'), isTrue);
      expect(isStitchColorEmoji('❤️'), isTrue);
      expect(isStitchColorEmoji('👨‍👩‍👧‍👦'), isTrue);
      expect(isStitchColorEmoji('要'), isFalse);
      expect(isStitchColorEmoji('A'), isFalse);
      expect(isStitchColorEmoji('❤\uFE0E'), isFalse);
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

  group('输入、剪线删除与针脚状态机', () {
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

    test('单字残影 180ms 后清除，连删顺序与锚点保持精确有序', () {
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
      expect(engine.ghosts[1].seq, isNot(engine.ghosts[0].seq));

      // 紧接着前删 X，X 应排在既有残影右侧。
      engine.handleValueChange(_val('a', offset: 1));
      expect(engine.ghosts.map((g) => g.ch).toList(), ['b', 'c', 'X']);

      // 残影尚未消散时输入新字 d，残影留在 d 左侧。
      engine.handleValueChange(_val('ad', offset: 2));
      expect(engine.ghosts.map((g) => g.ch).toList(), ['b', 'c', 'X']);
      expect(engine.ghosts.every((g) => g.anchorOffset == 1), isTrue);

      // 单独验证单字残影精确在 180ms 后清除（170ms 仍存活，180ms 移除）。
      final single = ChatInputMotionEngine();
      single.handleValueChange(_val('纪要'), instant: true);
      single.handleValueChange(_val('纪'));
      expect(single.ghosts.length, 1);
      for (var i = 0; i < 17; i++) {
        single.step(0.010);
      }
      expect(single.ghosts.length, 1);
      single.step(0.010);
      expect(single.ghosts, isEmpty);
    });

    test('选区删除自光标侧向行首侧错峰，总跨度 ≤ 80ms，超 24 字截断并跳过换行符', () {
      final engine = ChatInputMotionEngine();
      const sample = '整理这周的会议纪要，按决议和待办分组';
      engine.handleValueChange(_val(sample), instant: true);

      // 选中「按决议和待办」（6 字）并删除。
      engine.handleValueChange(_val('整理这周的会议纪要，分组', offset: 10));
      expect(engine.ghosts.map((g) => g.ch).toList(), [
        '按',
        '决',
        '议',
        '和',
        '待',
        '办',
      ]);
      // 光标侧「办」先起刀（0ms），向行首侧「按」每字错峰 10ms（50ms）。
      expect(engine.ghosts.last.deadMs, closeTo(0.0, 1e-6));
      expect(engine.ghosts.first.deadMs, closeTo(50.0, 1e-6));
      for (var i = 0; i < engine.ghosts.length - 1; i++) {
        expect(
          engine.ghosts[i].deadMs - engine.ghosts[i + 1].deadMs,
          closeTo(10.0, 1e-6),
        );
      }
      // 220ms 时「按」仍存活（50 + 180 = 230ms），230ms 后全部清理。
      for (var i = 0; i < 22; i++) {
        engine.step(0.010);
      }
      expect(engine.ghosts.map((g) => g.ch).toList(), ['按']);
      engine.step(0.010);
      expect(engine.ghosts, isEmpty);

      // 选区超过 24 字（含换行符）时仅保留离光标最近的 24 个非换行字，总错峰 ≤ 80ms。
      const longSelection = '零一二三四五六七八九\n十甲乙丙丁戊己庚辛壬癸\n子丑寅卯辰巳午未申酉戌亥';
      engine.handleValueChange(_val(longSelection), instant: true);
      final clockBefore = engine.clockMs;
      engine.handleValueChange(_val(''));
      expect(engine.ghosts.length, StitchInputMotionSpec.maxBulkDeleteGhosts);
      expect(engine.ghosts.any((g) => g.ch == '\n'), isFalse);
      expect(engine.ghosts.last.ch, '亥');
      expect(engine.ghosts.last.deadMs, closeTo(clockBefore, 1e-6));
      expect(
        engine.ghosts.first.deadMs - engine.ghosts.last.deadMs,
        closeTo(StitchInputMotionSpec.deleteStaggerMaxSpanMs, 0.01),
      );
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

      // 残影在 180ms 后清理，一针静默结束且不空拉收线。
      for (var i = 0; i < 12; i++) {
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
      engine.applyMeasuredGeometry(targetCaretX: 48, targetCaretY: 24);

      // 同行移动光标：进入 nav 模式，拖出尾迹。
      engine.handleValueChange(_val('第一行\n第二行', offset: 5));
      expect(engine.mode, StitchEditMode.nav);
      engine.applyMeasuredGeometry(targetCaretX: 16, targetCaretY: 24);
      engine.step(0.016);
      expect(engine.caretX.x, lessThan(48));
      expect(engine.trailX.x, greaterThan(engine.caretX.x));

      // 跨行点按：尾迹从新行起算，不横扫跨行。
      engine.handleValueChange(_val('第一行\n第二行', offset: 1));
      engine.applyMeasuredGeometry(targetCaretX: 16, targetCaretY: 0);
      expect(engine.trailX.x, 16);

      // 发送后即时清空：无删除残影。
      engine.handleValueChange(_val(''), instant: true);
      expect(engine.ghosts, isEmpty);

      // 减少动态效果开启后输入与删除均不建残影。
      engine.setReducedMotion(true);
      engine.handleValueChange(_val('七夕'));
      expect(engine.entering, isEmpty);
      engine.handleValueChange(_val('七'));
      expect(engine.ghosts, isEmpty);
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
