import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/generative_ui/engine/ui_expression_engine.dart';

void main() {
  late UiExpressionEngine engine;

  setUp(() {
    engine = UiExpressionEngine();
  });

  group('基础运算与格式化函数', () {
    test('支持四则运算、幂运算、逻辑比较、空值合并与三元表达式', () {
      expect(engine.evaluate('1 + 2 * 3', const {}), 7);
      expect(engine.evaluate('(1 + 2) ** 3', const {}), 27);
      expect(engine.evaluate('missing ?? 42', const {}), 42);
      expect(engine.evaluate('x > 10 ? "高" : "低"', const {'x': 15}), '高');
      expect(
        engine.evaluate('!flag && count >= 2', const {
          'flag': false,
          'count': 2,
        }),
        isTrue,
      );
    });

    test('金融函数 pmt 与 fv 计算准确且处理零利率边界', () {
      // 100 万，年利率 3.6%，30 年（360 期）等额本息月供约 4546.46 元
      final monthly = engine.evaluate(
        'pmt(rate / 100 / 12, years * 12, principal * 10000)',
        const {'rate': 3.6, 'years': 30, 'principal': 100},
      ) as num;
      expect(monthly.abs(), closeTo(4546.46, 0.5));

      // 零利率直接平摊本金
      final zeroRate = engine.evaluate('pmt(0, 12, 1200)', const {}) as num;
      expect(zeroRate.abs(), closeTo(100, 1e-6));

      final futureVal =
          engine.evaluate('fv(0.05, 2, 0, -100)', const {}) as num;
      expect(futureVal.abs(), closeTo(110.25, 0.01));
    });

    test('数字格式化与颜色辅助函数输出符合预期', () {
      expect(engine.evaluate('fixed(3.14159, 2)', const {}), '3.14');
      expect(
        engine.evaluate('formatNumber(1234567.89, 1)', const {}),
        '1,234,567.9',
      );
      expect(engine.evaluate('percent(0.356, 1)', const {}), '35.6%');
      expect(engine.evaluate('hex(255, 0, 128)', const {}), '#FF0080');
      expect(engine.evaluate('rgb(200, 100, 50)', const {}), isA<String>());
      expect(engine.evaluate('hsl(120, 50, 50)', const {}), isA<String>());
    });
  });

  group('三角、几何路径与集合变换', () {
    test('samplePath、polyline 与 arcPath 生成合法 SVG Path 字符串', () {
      final sinePath = engine.evaluate(
        'samplePath(0, 180, 18, a => [a, 100 - 50 * sin(rad(a))])',
        const {},
      ) as String;
      expect(sinePath.startsWith('M '), isTrue);
      expect(sinePath.contains('L '), isTrue);

      final poly = engine.evaluate('polyline(pts, p => [p.x, p.y])', const {
        'pts': [
          {'x': 0, 'y': 0},
          {'x': 10, 'y': 20},
          {'x': 30, 'y': 10},
        ],
      }) as String;
      expect(poly, contains('0.0,0.0'));
      expect(poly, contains('30.0,10.0'));

      final arc =
          engine.evaluate('arcPath(100, 100, 50, 0, 90)', const {}) as String;
      expect(arc, startsWith('M '));
      expect(arc, contains('A 50'));
    });

    test('集合函数支持 filter / map / sortBy / sum / avg / take / join', () {
      final scope = <String, Object?>{
        'rows': [
          {'name': '甲', 'score': 80},
          {'name': '乙', 'score': 95},
          {'name': '丙', 'score': 60},
        ],
      };
      expect(engine.evaluate('sum(map(rows, r => r.score))', scope), 235);
      expect(
        engine.evaluate('avg(map(rows, r => r.score))', scope),
        closeTo(78.33, 0.01),
      );
      expect(
        engine.evaluate('count(filter(rows, r => r.score >= 80))', scope),
        2,
      );
      final topNames = engine.evaluate(
        'join(map(take(sortBy(rows, r => -r.score), 2), r => r.name), " / ")',
        scope,
      );
      expect(topNames, '乙 / 甲');
      final byFieldDesc = engine.evaluate(
        'join(map(take(sortBy(rows, "score", "desc"), 2), r => r.name), " / ")',
        scope,
      );
      expect(byFieldDesc, '乙 / 甲');
    });

    test('高密度 samplePath 曲线（官方 72 步与 180 步万花尺）在默认步数预算内正常求值', () {
      final officialPath = engine.evaluate(
        'samplePath(0, 360, 72, a => [188 + a/360*116, 100 - 72*sin(rad(a))])',
        const {},
      ) as String;
      expect(officialPath.startsWith('M '), isTrue);
      expect(officialPath.contains(' L '), isTrue);

      final spirographPath = engine.evaluate(
        'samplePath(0, 2880, 1200, t => [160 + 1.25 * ((48 - rr) * cos(rad(t)) + dd * cos(rad(t * (48 - rr) / rr))), 160 + 1.25 * ((48 - rr) * sin(rad(t)) - dd * sin(rad(t * (48 - rr) / rr)))])',
        const {'rr': 22.0, 'dd': 38.0},
      ) as String;
      expect(spirographPath.startsWith('M '), isTrue);
      expect(spirographPath.contains(' L '), isTrue);
    });

    test('表达式字符串兼容配对中文弯引号，游离弯引号报受控语法错误', () {
      expect(
        engine.evaluate('“r=” + str(rr) + “, d=” + str(dd)', const {
          'rr': 22.0,
          'dd': 38.0,
        }),
        'r=22, d=38',
      );
      expect(engine.evaluate('‘ok’', const {}), 'ok');
      expect(engine.validateSyntax('“unclosed'), isNotNull);
      expect(engine.validateSyntax('a + ”'), isNotNull);
    });

    test('支持 JS 风格反引号模板字符串与嵌套插值，并校验白名单与闭合边界', () {
      expect(
        engine.evaluate(
          r'`a1=${a1}° a2=${a2}° damp=${damp} mass=${mass}kg`',
          const {'a1': 120.0, 'a2': -10.0, 'damp': 0.0, 'mass': 1.0},
        ),
        'a1=120° a2=-10° damp=0 mass=1kg',
      );
      expect(
        engine.evaluate(
          r'`状态=${x > 0 ? "正" : "负"}，比例=${fixed(x / 3, 2)}`',
          const {'x': 10.0},
        ),
        '状态=正，比例=3.33',
      );
      expect(engine.evaluate(r'`纯文本 \`\$`', const {}), r'纯文本 `$');
      expect(engine.evaluate('``', const {}), '');

      // 异常与安全边界
      expect(engine.validateSyntax('`未闭合'), isNotNull);
      expect(engine.validateSyntax(r'`${}`'), isNotNull);
      expect(engine.validateSyntax(r'`${evilEval(1)}`'), isNotNull);
    });

    test('三角与角度换算精确', () {
      expect(
        engine.evaluate('sin(rad(30))', const {}) as num,
        closeTo(0.5, 1e-6),
      );
      expect(
        engine.evaluate('cos(rad(60))', const {}) as num,
        closeTo(0.5, 1e-6),
      );
      expect(
        engine.evaluate('deg(${math.pi})', const {}) as num,
        closeTo(180, 1e-6),
      );
    });
  });

  group('安全隔离与异常边界', () {
    test('除以零与非有限数受控处理，不抛出未捕获崩溃', () {
      final divZero = engine.evaluate('1 / 0', const {});
      expect(engine.evaluate('isFinite(x)', {'x': divZero}), isFalse);
      expect(engine.evaluate('isFinite(42)', const {}), isTrue);
    });

    test('数据与代码严格隔离：作用域字符串绝不被二次求值', () {
      final payload = 'pmt(0.01, 12, 1000) + 1';
      final result = engine.evaluate('userInput', {'userInput': payload});
      expect(result, payload);
    });

    test('未注册函数调用与越界深度/步数抛出受控 UiExprException', () {
      expect(
        () => engine.evaluate('eval("1+1")', const {}),
        throwsA(isA<UiExprException>()),
      );

      final shallow = UiExpressionEngine(maxDepth: 4);
      expect(
        () => shallow.evaluate('((((((1))))))', const {}),
        throwsA(isA<UiExprException>()),
      );

      final tightSteps = UiExpressionEngine(maxSteps: 10);
      expect(
        () => tightSteps.evaluate(
          'samplePath(0, 100, 200, x => [x, x])',
          const {},
        ),
        throwsA(isA<UiExprException>()),
      );
    });

    test('validateSyntax 识别非法语法并给出可读错误', () {
      expect(engine.validateSyntax('a + b * 2'), isNull);
      expect(engine.validateSyntax(''), isNotNull);
      expect(engine.validateSyntax('a + (b * 2'), isNotNull);
      expect(engine.validateSyntax('1 2 3'), isNotNull);
    });
  });
}
