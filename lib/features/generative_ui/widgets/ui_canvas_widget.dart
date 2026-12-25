import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../engine/ui_expression_engine.dart';
import '../models/ui_document.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';
import 'ui_node_renderer.dart';

/// 生成式 UI 通用矢量 `<Canvas>` 绘制器（严格对齐设计稿规范 03 与场景 ⑦）。
///
/// 支持 `Line`、`Rect`、`Circle`、`Path`（完整 SVG 路径含弧线）、`Polygon`、`CanvasText`
/// 六类原语；非有限数值（NaN/Infinity）自动降级为局部赭色错误条；交互画布采用「先点入交互
/// 再拖动」策略，避免与对话列表垂直滚动冲突。
class UiCanvasWidget extends StatelessWidget {
  const UiCanvasWidget({
    required this.node,
    required this.controller,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Object?> extraScope;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildCanvas(context),
      controller: controller,
      node: node,
    );
  }

  Widget _buildCanvas(BuildContext context) {
    final qy = context.qy;
    var viewW = controller.evalNum(node.attr('width'), extra: extraScope);
    var viewH = controller.evalNum(node.attr('height'), extra: extraScope);
    final viewBoxRaw = controller.evalString(
      node.attr('viewBox'),
      extra: extraScope,
    );
    if (viewBoxRaw.trim().isNotEmpty) {
      final nums = RegExp(r'-?(?:\d+\.?\d*|\.\d+)')
          .allMatches(viewBoxRaw)
          .map((m) => double.tryParse(m.group(0)!))
          .whereType<double>()
          .toList();
      if (nums.length >= 4) {
        viewW ??= nums[2];
        viewH ??= nums[3];
      }
    }
    final resolvedW = (viewW ?? 320).clamp(40.0, 4096.0);
    final resolvedH = (viewH ?? 220).clamp(40.0, 4096.0);
    final ariaLabel = controller.evalString(
      node.attr('ariaLabel') ?? node.attr('label'),
      fallback: '矢量图示',
      extra: extraScope,
    );
    final bindX = node.literalString('bindX');
    final bindY = node.literalString('bindY');
    final interactive =
        node.literalBool('interactive') || bindX != null || bindY != null;
    final engaged = interactive && controller.isCanvasEngaged(node.key);
    final bgRaw = controller
        .evalString(
          node.attr('background') ?? node.attr('bg'),
          extra: extraScope,
        )
        .trim();
    final bgOverride = bgRaw.isEmpty
        ? null
        : UiColorResolver.resolve(bgRaw, qy);

    final commands = <_CanvasCommand>[];
    String? errorMsg;
    try {
      _collectCommands(node.children, commands, qy, extraScope);
    } on UiExprException catch (e) {
      errorMsg = e.message;
    } on _CanvasGeometryError catch (e) {
      errorMsg = e.message;
    }

    if (errorMsg != null) {
      controller.recordRuntimeDiagnostic(
        UiDiagnostic(
          severity: UiDiagnosticSeverity.error,
          message: 'Canvas 渲染失败：$errorMsg',
          nodeKey: node.key,
          code: 'runtime_canvas_error',
        ),
      );
      return UiSubtreeErrorBox(message: UiSubtreeErrorBox.sanitize(errorMsg));
    }
    controller.clearNodeRuntimeDiagnostic(node.key);

    return Semantics(
      label: ariaLabel,
      image: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : resolvedW;
          final explicitAspect = _parseAspectRatio(
            controller.evalString(node.attr('aspectRatio'), extra: extraScope),
          );
          final aspect = explicitAspect ?? (resolvedW / resolvedH);
          final renderH = (maxW / aspect).clamp(110.0, 380.0);

          void handlePointer(Offset localPos, Size boxSize) {
            if (!engaged) return;
            final scale = math.min(
              boxSize.width / resolvedW,
              boxSize.height / resolvedH,
            );
            final dx = (boxSize.width - resolvedW * scale) / 2;
            final dy = (boxSize.height - resolvedH * scale) / 2;
            final vx = ((localPos.dx - dx) / scale).clamp(0.0, resolvedW);
            final vy = ((localPos.dy - dy) / scale).clamp(0.0, resolvedH);
            if (bindX != null) controller.setField(bindX, vx);
            if (bindY != null) controller.setField(bindY, vy);
          }

          Widget canvasSurface = ClipRRect(
            borderRadius: AppRadius.innerAll,
            child: CustomPaint(
              size: Size(maxW, renderH),
              painter: _UiVectorCanvasPainter(
                viewWidth: resolvedW,
                viewHeight: resolvedH,
                commands: commands,
                defaultInk: qy.ink,
              ),
            ),
          );

          if (interactive) {
            canvasSurface = GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (!engaged) {
                  controller.setCanvasEngaged(node.key, true);
                } else {
                  handlePointer(d.localPosition, Size(maxW, renderH));
                }
              },
              onPanUpdate: engaged
                  ? (d) => handlePointer(d.localPosition, Size(maxW, renderH))
                  : null,
              child: canvasSurface,
            );
          }

          return Container(
            width: maxW,
            height: renderH,
            decoration: BoxDecoration(
              color: bgOverride ?? qy.bg,
              borderRadius: AppRadius.innerAll,
              border: Border.all(
                color: engaged ? qy.accent : qy.line,
                width: engaged ? 1.5 : 1,
              ),
            ),
            child: Stack(
              children: [
                Positioned.fill(child: canvasSurface),
                if (engaged)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: qy.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                        side: BorderSide(color: qy.line),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () =>
                            controller.setCanvasEngaged(node.key, false),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            '退出交互',
                            style: TextStyle(
                              fontSize: 11,
                              height: 14 / 11,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  static double? _parseAspectRatio(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    if (t.contains(':')) {
      final parts = t.split(':');
      if (parts.length == 2) {
        final a = double.tryParse(parts[0].trim());
        final b = double.tryParse(parts[1].trim());
        if (a != null && b != null && a > 0 && b > 0) {
          return (a / b).clamp(0.4, 3.0);
        }
      }
      return null;
    }
    final v = double.tryParse(t);
    return v != null && v > 0 ? v.clamp(0.4, 3.0) : null;
  }

  void _collectCommands(
    List<UiNode> nodes,
    List<_CanvasCommand> out,
    QiaoyueColors qy,
    Map<String, Object?> scope,
  ) {
    for (var idx = 0; idx < nodes.length; idx++) {
      final child = nodes[idx];
      if (!UiNodeRenderer.isNodeVisible(child, controller, extraScope: scope)) {
        if (child.type == 'If' &&
            idx + 1 < nodes.length &&
            nodes[idx + 1].type == 'Else') {
          idx++;
        }
        continue;
      }
      if (child.nodeError != null) {
        throw _CanvasGeometryError(child.nodeError!);
      }
      if (child.type == 'If') {
        final ok = controller.evalBool(
          child.attr('test') ?? child.attr('when') ?? child.attr('condition'),
          extra: scope,
        );
        final thenKids = <UiNode>[];
        UiNode? nestedElse;
        for (final c in child.children) {
          if (c.type == 'Else') {
            nestedElse = c;
          } else {
            thenKids.add(c);
          }
        }
        UiNode? siblingElse;
        if (idx + 1 < nodes.length && nodes[idx + 1].type == 'Else') {
          siblingElse = nodes[++idx];
        }
        final branch = ok
            ? thenKids
            : (nestedElse?.children ??
                  siblingElse?.children ??
                  const <UiNode>[]);
        _collectCommands(branch, out, qy, scope);
        continue;
      }
      if (child.type == 'Else') continue;
      if (child.type == 'ForEach') {
        final rawItems = controller.evalAttr(child.attr('items'), extra: scope);
        if (rawItems is List) {
          final itemVar = child.literalString('as') ?? 'item';
          final idxVar = child.literalString('indexAs') ?? 'index';
          final limit = rawItems.length.clamp(0, 200);
          for (var i = 0; i < limit; i++) {
            _collectCommands(child.children, out, qy, {
              ...scope,
              itemVar: rawItems[i],
              idxVar: i,
            });
          }
        }
        continue;
      }

      double reqNum(String name, [double? fallback]) {
        final v = controller.evalNum(child.attr(name), extra: scope);
        if (v == null) {
          if (fallback != null) return fallback;
          throw _CanvasGeometryError('画布节点 ${child.type} 缺少数值 $name');
        }
        if (!v.isFinite) {
          throw _CanvasGeometryError('画布数值溢出或无效（$name）');
        }
        return v;
      }

      final stroke =
          UiColorResolver.resolve(
            controller.evalString(child.attr('stroke'), extra: scope),
            qy,
          ) ??
          UiColorResolver.resolve(
            controller.evalString(child.attr('color'), extra: scope),
            qy,
          );
      final fill = UiColorResolver.resolve(
        controller.evalString(child.attr('fill'), extra: scope),
        qy,
      );
      final strokeWidth = reqNum('strokeWidth', 1.5).clamp(0.5, 24.0);
      final opacity = reqNum('opacity', 1.0).clamp(0.0, 1.0);
      final fillOpacity = reqNum('fillOpacity', 1.0).clamp(0.0, 1.0);
      final dashed =
          child.literalBool('dashed') ||
          (controller.evalString(child.attr('dash'), extra: scope)).isNotEmpty;

      switch (child.type) {
        case 'Line':
          out.add(
            _LineCmd(
              x1: reqNum('x1', 0),
              y1: reqNum('y1', 0),
              x2: reqNum('x2', 0),
              y2: reqNum('y2', 0),
              stroke: stroke ?? qy.ink,
              strokeWidth: strokeWidth,
              dashed: dashed,
              opacity: opacity,
            ),
          );
        case 'Rect':
          out.add(
            _RectCmd(
              x: reqNum('x', 0),
              y: reqNum('y', 0),
              w: reqNum('width', reqNum('w', 0)),
              h: reqNum('height', reqNum('h', 0)),
              rx: reqNum('rx', reqNum('radius', 0)),
              fill: fill,
              stroke: stroke,
              strokeWidth: strokeWidth,
              opacity: opacity,
            ),
          );
        case 'Circle':
          out.add(
            _CircleCmd(
              cx: reqNum('cx', reqNum('x', 0)),
              cy: reqNum('cy', reqNum('y', 0)),
              r: reqNum('r', 4).abs(),
              fill: fill,
              stroke: stroke,
              strokeWidth: strokeWidth,
              dashed: dashed,
              opacity: opacity,
            ),
          );
        case 'Path':
          final d = controller.evalString(child.attr('d'), extra: scope);
          if (d.trim().isEmpty) continue;
          final path = _parseSvgPath(d);
          out.add(
            _PathCmd(
              path: path,
              fill: fill,
              stroke: stroke ?? (fill == null ? qy.ink : null),
              strokeWidth: strokeWidth,
              dashed: dashed,
              opacity: opacity,
            ),
          );
        case 'Polygon':
          final rawPoints = controller.evalAttr(
            child.attr('points'),
            extra: scope,
          );
          final pts = _parsePoints(rawPoints);
          if (pts.length >= 2) {
            out.add(
              _PolygonCmd(
                points: pts,
                fill: fill,
                fillOpacity: fillOpacity,
                stroke: stroke,
                strokeWidth: strokeWidth,
                opacity: opacity,
              ),
            );
          }
        case 'CanvasText':
          final text = controller.evalString(
            child.attr('text') ?? child.attr('value'),
            fallback: child.textContent ?? '',
            extra: scope,
          );
          final color =
              UiColorResolver.resolve(
                controller.evalString(child.attr('color'), extra: scope),
                qy,
              ) ??
              fill ??
              qy.ink;
          final fontSize = reqNum(
            'size',
            reqNum('fontSize', 11),
          ).clamp(8.0, 48.0);
          final anchor = controller
              .evalString(child.attr('anchor'), fallback: 'start', extra: scope)
              .toLowerCase();
          final mono = child.literalBool('mono');
          final bold = child.literalBool('bold');
          out.add(
            _TextCmd(
              x: reqNum('x', 0),
              y: reqNum('y', 0),
              text: text,
              color: color,
              fontSize: fontSize,
              anchor: anchor,
              mono: mono,
              bold: bold,
              opacity: opacity,
            ),
          );
      }
    }
  }

  static List<Offset> _parsePoints(Object? raw) {
    final pts = <Offset>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is List && item.length >= 2) {
          final x = (item[0] as num?)?.toDouble();
          final y = (item[1] as num?)?.toDouble();
          if (x == null || y == null || !x.isFinite || !y.isFinite) {
            throw const _CanvasGeometryError('多边形坐标包含无效数值');
          }
          pts.add(Offset(x, y));
        } else if (item is Map) {
          final x = (item['x'] as num?)?.toDouble();
          final y = (item['y'] as num?)?.toDouble();
          if (x == null || y == null || !x.isFinite || !y.isFinite) {
            throw const _CanvasGeometryError('多边形坐标包含无效数值');
          }
          pts.add(Offset(x, y));
        }
      }
      return pts;
    }
    if (raw is String) {
      final nums = RegExp(r'-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?')
          .allMatches(raw)
          .map((m) => double.parse(m.group(0)!))
          .toList();
      for (var i = 0; i + 1 < nums.length; i += 2) {
        if (!nums[i].isFinite || !nums[i + 1].isFinite) {
          throw const _CanvasGeometryError('多边形坐标包含无效数值');
        }
        pts.add(Offset(nums[i], nums[i + 1]));
      }
    }
    return pts;
  }

  /// 完整支持 M/L/H/V/Q/T/C/S/A/Z 绝对与相对指令的轻量 SVG Path 解析器。
  static Path _parseSvgPath(String d) {
    final path = Path();
    final tokens = RegExp(
      r'[MmLlHhVvQqTtCcSsAaZz]|-?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?',
    ).allMatches(d).map((m) => m.group(0)!).toList();

    var i = 0;
    var cmd = '';
    var cx = 0.0;
    var cy = 0.0;
    var sx = 0.0;
    var sy = 0.0;
    var lastCtrlX = 0.0;
    var lastCtrlY = 0.0;
    var lastCmd = '';

    bool isCmd(String t) => t.length == 1 && RegExp(r'[A-Za-z]').hasMatch(t);
    double nextNum() {
      if (i >= tokens.length || isCmd(tokens[i])) {
        throw const _CanvasGeometryError('路径指令缺少坐标参数');
      }
      final v = double.tryParse(tokens[i++]);
      if (v == null || !v.isFinite) {
        throw const _CanvasGeometryError('路径坐标包含无效数值');
      }
      return v;
    }

    while (i < tokens.length) {
      if (isCmd(tokens[i])) {
        cmd = tokens[i++];
      }
      if (cmd.isEmpty) break;
      final rel = cmd == cmd.toLowerCase();
      switch (cmd.toUpperCase()) {
        case 'M':
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.moveTo(x, y);
          cx = sx = x;
          cy = sy = y;
          cmd = rel ? 'l' : 'L';
        case 'L':
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.lineTo(x, y);
          cx = x;
          cy = y;
        case 'H':
          final x = nextNum() + (rel ? cx : 0);
          path.lineTo(x, cy);
          cx = x;
        case 'V':
          final y = nextNum() + (rel ? cy : 0);
          path.lineTo(cx, y);
          cy = y;
        case 'Q':
          final x1 = nextNum() + (rel ? cx : 0);
          final y1 = nextNum() + (rel ? cy : 0);
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.quadraticBezierTo(x1, y1, x, y);
          lastCtrlX = x1;
          lastCtrlY = y1;
          cx = x;
          cy = y;
        case 'T':
          final x1 = (lastCmd == 'Q' || lastCmd == 'T')
              ? 2 * cx - lastCtrlX
              : cx;
          final y1 = (lastCmd == 'Q' || lastCmd == 'T')
              ? 2 * cy - lastCtrlY
              : cy;
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.quadraticBezierTo(x1, y1, x, y);
          lastCtrlX = x1;
          lastCtrlY = y1;
          cx = x;
          cy = y;
        case 'C':
          final x1 = nextNum() + (rel ? cx : 0);
          final y1 = nextNum() + (rel ? cy : 0);
          final x2 = nextNum() + (rel ? cx : 0);
          final y2 = nextNum() + (rel ? cy : 0);
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.cubicTo(x1, y1, x2, y2, x, y);
          lastCtrlX = x2;
          lastCtrlY = y2;
          cx = x;
          cy = y;
        case 'S':
          final x1 = (lastCmd == 'C' || lastCmd == 'S')
              ? 2 * cx - lastCtrlX
              : cx;
          final y1 = (lastCmd == 'C' || lastCmd == 'S')
              ? 2 * cy - lastCtrlY
              : cy;
          final x2 = nextNum() + (rel ? cx : 0);
          final y2 = nextNum() + (rel ? cy : 0);
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.cubicTo(x1, y1, x2, y2, x, y);
          lastCtrlX = x2;
          lastCtrlY = y2;
          cx = x;
          cy = y;
        case 'A':
          final rx = nextNum().abs();
          final ry = nextNum().abs();
          final rot = nextNum();
          final largeArc = nextNum() != 0;
          final sweep = nextNum() != 0;
          final x = nextNum() + (rel ? cx : 0);
          final y = nextNum() + (rel ? cy : 0);
          path.arcToPoint(
            Offset(x, y),
            radius: Radius.elliptical(rx, ry),
            rotation: rot,
            largeArc: largeArc,
            clockwise: sweep,
          );
          cx = x;
          cy = y;
        case 'Z':
          path.close();
          cx = sx;
          cy = sy;
          cmd = '';
        default:
          i++;
      }
      lastCmd = cmd.toUpperCase();
    }
    return path;
  }
}

class _CanvasGeometryError implements Exception {
  const _CanvasGeometryError(this.message);
  final String message;
}

sealed class _CanvasCommand {
  const _CanvasCommand();
}

class _LineCmd extends _CanvasCommand {
  const _LineCmd({
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.stroke,
    required this.strokeWidth,
    required this.dashed,
    required this.opacity,
  });

  final double x1, y1, x2, y2, strokeWidth, opacity;
  final Color stroke;
  final bool dashed;
}

class _RectCmd extends _CanvasCommand {
  const _RectCmd({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.rx,
    required this.fill,
    required this.stroke,
    required this.strokeWidth,
    required this.opacity,
  });

  final double x, y, w, h, rx, strokeWidth, opacity;
  final Color? fill, stroke;
}

class _CircleCmd extends _CanvasCommand {
  const _CircleCmd({
    required this.cx,
    required this.cy,
    required this.r,
    required this.fill,
    required this.stroke,
    required this.strokeWidth,
    required this.dashed,
    required this.opacity,
  });

  final double cx, cy, r, strokeWidth, opacity;
  final Color? fill, stroke;
  final bool dashed;
}

class _PathCmd extends _CanvasCommand {
  const _PathCmd({
    required this.path,
    required this.fill,
    required this.stroke,
    required this.strokeWidth,
    required this.dashed,
    required this.opacity,
  });

  final Path path;
  final Color? fill, stroke;
  final double strokeWidth, opacity;
  final bool dashed;
}

class _PolygonCmd extends _CanvasCommand {
  const _PolygonCmd({
    required this.points,
    required this.fill,
    required this.fillOpacity,
    required this.stroke,
    required this.strokeWidth,
    required this.opacity,
  });

  final List<Offset> points;
  final Color? fill, stroke;
  final double strokeWidth, opacity, fillOpacity;
}

class _TextCmd extends _CanvasCommand {
  const _TextCmd({
    required this.x,
    required this.y,
    required this.text,
    required this.color,
    required this.fontSize,
    required this.anchor,
    required this.mono,
    required this.bold,
    required this.opacity,
  });

  final double x, y, fontSize, opacity;
  final String text, anchor;
  final Color color;
  final bool mono, bold;
}

class _UiVectorCanvasPainter extends CustomPainter {
  const _UiVectorCanvasPainter({
    required this.viewWidth,
    required this.viewHeight,
    required this.commands,
    required this.defaultInk,
  });

  final double viewWidth;
  final double viewHeight;
  final List<_CanvasCommand> commands;
  final Color defaultInk;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final scale = math.min(size.width / viewWidth, size.height / viewHeight);
    final dx = (size.width - viewWidth * scale) / 2;
    final dy = (size.height - viewHeight * scale) / 2;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);

    for (final cmd in commands) {
      switch (cmd) {
        case _LineCmd():
          final paint = Paint()
            ..color = cmd.stroke.withValues(alpha: cmd.stroke.a * cmd.opacity)
            ..style = PaintingStyle.stroke
            ..strokeWidth = cmd.strokeWidth
            ..strokeCap = StrokeCap.round;
          if (cmd.dashed) {
            _drawDashedPath(
              canvas,
              Path()
                ..moveTo(cmd.x1, cmd.y1)
                ..lineTo(cmd.x2, cmd.y2),
              paint,
            );
          } else {
            canvas.drawLine(
              Offset(cmd.x1, cmd.y1),
              Offset(cmd.x2, cmd.y2),
              paint,
            );
          }

        case _RectCmd():
          final rrect = RRect.fromRectAndRadius(
            Rect.fromLTWH(cmd.x, cmd.y, cmd.w, cmd.h),
            Radius.circular(cmd.rx),
          );
          if (cmd.fill != null && cmd.fill != Colors.transparent) {
            canvas.drawRRect(
              rrect,
              Paint()
                ..color = cmd.fill!.withValues(alpha: cmd.fill!.a * cmd.opacity)
                ..style = PaintingStyle.fill,
            );
          }
          if (cmd.stroke != null && cmd.stroke != Colors.transparent) {
            canvas.drawRRect(
              rrect,
              Paint()
                ..color = cmd.stroke!.withValues(
                  alpha: cmd.stroke!.a * cmd.opacity,
                )
                ..style = PaintingStyle.stroke
                ..strokeWidth = cmd.strokeWidth,
            );
          }

        case _CircleCmd():
          final center = Offset(cmd.cx, cmd.cy);
          if (cmd.fill != null && cmd.fill != Colors.transparent) {
            canvas.drawCircle(
              center,
              cmd.r,
              Paint()
                ..color = cmd.fill!.withValues(alpha: cmd.fill!.a * cmd.opacity)
                ..style = PaintingStyle.fill,
            );
          }
          if (cmd.stroke != null && cmd.stroke != Colors.transparent) {
            final paint = Paint()
              ..color = cmd.stroke!.withValues(
                alpha: cmd.stroke!.a * cmd.opacity,
              )
              ..style = PaintingStyle.stroke
              ..strokeWidth = cmd.strokeWidth;
            if (cmd.dashed) {
              _drawDashedPath(
                canvas,
                Path()..addOval(Rect.fromCircle(center: center, radius: cmd.r)),
                paint,
              );
            } else {
              canvas.drawCircle(center, cmd.r, paint);
            }
          }

        case _PathCmd():
          if (cmd.fill != null && cmd.fill != Colors.transparent) {
            canvas.drawPath(
              cmd.path,
              Paint()
                ..color = cmd.fill!.withValues(alpha: cmd.fill!.a * cmd.opacity)
                ..style = PaintingStyle.fill,
            );
          }
          if (cmd.stroke != null && cmd.stroke != Colors.transparent) {
            final paint = Paint()
              ..color = cmd.stroke!.withValues(
                alpha: cmd.stroke!.a * cmd.opacity,
              )
              ..style = PaintingStyle.stroke
              ..strokeWidth = cmd.strokeWidth
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round;
            if (cmd.dashed) {
              _drawDashedPath(canvas, cmd.path, paint);
            } else {
              canvas.drawPath(cmd.path, paint);
            }
          }

        case _PolygonCmd():
          final p = Path()..moveTo(cmd.points.first.dx, cmd.points.first.dy);
          for (var i = 1; i < cmd.points.length; i++) {
            p.lineTo(cmd.points[i].dx, cmd.points[i].dy);
          }
          p.close();
          if (cmd.fill != null && cmd.fill != Colors.transparent) {
            canvas.drawPath(
              p,
              Paint()
                ..color = cmd.fill!.withValues(
                  alpha: cmd.fill!.a * cmd.opacity * cmd.fillOpacity,
                )
                ..style = PaintingStyle.fill,
            );
          }
          if (cmd.stroke != null && cmd.stroke != Colors.transparent) {
            canvas.drawPath(
              p,
              Paint()
                ..color = cmd.stroke!.withValues(
                  alpha: cmd.stroke!.a * cmd.opacity,
                )
                ..style = PaintingStyle.stroke
                ..strokeWidth = cmd.strokeWidth
                ..strokeJoin = StrokeJoin.round,
            );
          }

        case _TextCmd():
          final style = cmd.mono
              ? QiaoyueTypography.mono(
                  fontSize: cmd.fontSize,
                  height: cmd.fontSize * 1.3,
                  fontWeight: cmd.bold ? FontWeight.w600 : FontWeight.w400,
                  color: cmd.color.withValues(alpha: cmd.color.a * cmd.opacity),
                )
              : TextStyle(
                  fontSize: cmd.fontSize,
                  height: 1.3,
                  fontWeight: cmd.bold ? FontWeight.w600 : FontWeight.w400,
                  color: cmd.color.withValues(alpha: cmd.color.a * cmd.opacity),
                );
          final tp = TextPainter(
            text: TextSpan(text: cmd.text, style: style),
            textDirection: TextDirection.ltr,
          )..layout();
          final ox = switch (cmd.anchor) {
            'middle' || 'center' => cmd.x - tp.width / 2,
            'end' || 'right' => cmd.x - tp.width,
            _ => cmd.x,
          };
          tp.paint(canvas, Offset(ox, cmd.y - tp.height / 2));
      }
    }
    canvas.restore();
  }

  static void _drawDashedPath(Canvas canvas, Path source, Paint paint) {
    const dash = 4.0;
    const gap = 3.5;
    for (final metric in source.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = math.min(dist + dash, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_UiVectorCanvasPainter oldDelegate) => true;
}
