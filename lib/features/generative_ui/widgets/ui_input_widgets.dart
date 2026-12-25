import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/external_web_link.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_menu_anchor.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../models/ui_action.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';
import 'ui_node_renderer.dart';
import 'ui_slider_control.dart';

/// 宿主动作派发回调集（由 [UiBlockHost] 注入，负责提交表单、续问与受控工具调用）。
class UiActionCallbacks {
  const UiActionCallbacks({
    this.onSubmit,
    this.onFollowup,
    this.onToolCall,
    this.onRefreshData,
    this.onViewTool,
  });

  final VoidCallback? onSubmit;
  final void Function(String prompt)? onFollowup;
  final void Function(
    String actionId,
    String toolName,
    Map<String, Object?> arguments,
  )?
  onToolCall;
  final VoidCallback? onRefreshData;
  final void Function(String toolCallId)? onViewTool;
}

class _UiOption {
  const _UiOption({required this.value, required this.label, this.subtitle});
  final String value;
  final String label;
  final String? subtitle;
}

/// 统一归一化选项值与状态值键（避免数字状态 `120.0` 与字符串选项 `"120"` 比对失配）。
String _optionKey(Object? raw) {
  if (raw == null) return '';
  if (raw is num) {
    if (!raw.isFinite) return raw.toString();
    if (raw == raw.truncateToDouble() && raw.abs() < 1e15) {
      return raw.truncate().toString();
    }
    return raw.toString();
  }
  final s = raw.toString().trim();
  if (s.contains('.')) {
    final parsed = double.tryParse(s);
    if (parsed != null &&
        parsed.isFinite &&
        parsed == parsed.truncateToDouble() &&
        parsed.abs() < 1e15) {
      return parsed.truncate().toString();
    }
  }
  return s;
}

/// 交互与表单控件渲染器：`Slider`、`Button`/`Action`、`Segmented`、`Choice`/`Chips`、
/// `Select`、`Input`、`Textarea`、`Checkbox`、`Switch`、`RadioGroup`。
///
/// 严格遵守规范 02：所有常规选中态一律用 `ink`，不抢茜色 `accent`；按钮不做按下缩放。
class UiInputNodeWidget extends StatelessWidget {
  const UiInputNodeWidget({
    required this.node,
    required this.controller,
    required this.actions,
    this.readOnly = false,
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final UiActionCallbacks actions;
  final bool readOnly;
  final Map<String, Object?> extraScope;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildInput(context),
      controller: controller,
      node: node,
    );
  }

  Widget _buildInput(BuildContext context) {
    final disabled =
        readOnly ||
        controller.submitted ||
        controller.evalBool(node.attr('disabled'), extra: extraScope);
    switch (node.type) {
      case 'Slider':
        return _buildSlider(context, disabled);
      case 'Button' || 'Action':
        return _buildButton(context, disabled);
      case 'Segmented':
        return _buildSegmented(context, disabled);
      case 'Choice' || 'Chips':
        return _buildChoice(context, disabled);
      case 'Select':
        return _UiSelectControl(
          node: node,
          controller: controller,
          options: _parseOptions(),
          disabled: disabled,
          extraScope: extraScope,
        );
      case 'Input':
        return _UiTextInputControl(
          node: node,
          controller: controller,
          disabled: disabled,
          multiline: false,
          extraScope: extraScope,
        );
      case 'Textarea':
        return _UiTextInputControl(
          node: node,
          controller: controller,
          disabled: disabled,
          multiline: true,
          extraScope: extraScope,
        );
      case 'Checkbox':
        return _buildCheckbox(context, disabled);
      case 'Switch':
        return _buildSwitch(context, disabled);
      case 'RadioGroup':
        return _buildRadioGroup(context, disabled);
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildSlider(BuildContext context, bool disabled) {
    final bind = node.literalString('bind') ?? '';
    final decl = controller.doc.stateByName(bind);
    final label = controller.evalString(
      node.attr('label'),
      fallback: decl?.perceive ?? bind,
      extra: extraScope,
    );
    final min =
        controller.evalNum(node.attr('min'), extra: extraScope) ??
        decl?.min ??
        0.0;
    final max =
        controller.evalNum(node.attr('max'), extra: extraScope) ??
        decl?.max ??
        100.0;
    final step =
        controller.evalNum(node.attr('step'), extra: extraScope) ?? decl?.step;
    final unit = controller.evalString(
      node.attr('unit'),
      fallback: decl?.unit ?? '',
      extra: extraScope,
    );
    final rawVal = bind.isNotEmpty
        ? controller.values[bind]
        : controller.evalNum(node.attr('value'), extra: extraScope);
    final cur = rawVal is num
        ? rawVal.toDouble()
        : (double.tryParse(rawVal?.toString() ?? '') ?? min);
    final adjusted =
        bind.isNotEmpty && controller.adjustedFieldNames.contains(bind);

    return UiSliderControl(
      label: label,
      value: cur.clamp(min, max),
      min: min,
      max: max > min ? max : min + 1,
      step: step,
      unit: unit,
      adjusted: adjusted,
      enabled: !disabled && bind.isNotEmpty,
      showTicks: node.literalBool('showTicks'),
      onChanged: (v) => controller.setField(bind, v),
    );
  }

  Widget _buildButton(BuildContext context, bool disabled) {
    final qy = context.qy;
    final kind =
        uiActionKindFromName(
          node.literalString('action') ?? node.literalString('kind'),
        ) ??
        (node.literalString('tool') != null
            ? UiActionKind.toolCall
            : (node.literalString('prompt') != null
                  ? UiActionKind.followup
                  : UiActionKind.set));

    final isPlayToggle =
        kind == UiActionKind.play &&
        controller.isPlaying &&
        controller.playingField ==
            (node.literalString('target') ?? node.literalString('bind'));

    final label = isPlayToggle
        ? (node.literalString('pauseLabel') ?? '暂停')
        : controller.evalString(
            node.attr('label'),
            fallback: node.textContent ?? '执行',
            extra: extraScope,
          );
    final variant = (node.literalString('variant') ?? 'primary')
        .trim()
        .toLowerCase();
    final iconName = isPlayToggle
        ? 'pause'
        : controller.evalString(node.attr('icon'), extra: extraScope);
    final fullWidth = node.literalBool('fullWidth');

    final (bg, fg, border) = switch (variant) {
      'secondary' || 'outline' => (qy.surface, qy.ink, qy.outline),
      'ghost' || 'text' => (Colors.transparent, qy.ink2, Colors.transparent),
      'danger' || 'err' => (qy.errBg, qy.err, qy.errBorder),
      'accent' => (qy.accent, qy.onAccent, Colors.transparent),
      _ => (qy.inkBtn, qy.onInkBtn, Colors.transparent),
    };

    final effectiveBg = disabled
        ? (variant == 'ghost' ? Colors.transparent : qy.disBg)
        : bg;
    final effectiveFg = disabled ? qy.disFg : fg;
    final effectiveBorder = disabled && border != Colors.transparent
        ? qy.line
        : border;

    void onTap() => _dispatchAction(context, kind);

    return Material(
      color: effectiveBg,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.innerAll,
        side: effectiveBorder == Colors.transparent
            ? BorderSide.none
            : BorderSide(color: effectiveBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: disabled ? null : onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: 40,
            minWidth: fullWidth ? double.infinity : 0,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (iconName.isNotEmpty) ...[
                  QiaoyueIcon(
                    UiIconResolver.resolve(iconName),
                    size: 15,
                    color: effectiveFg,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                      color: effectiveFg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _dispatchAction(BuildContext context, UiActionKind kind) {
    switch (kind) {
      case UiActionKind.set:
        final target =
            node.literalString('target') ?? node.literalString('bind');
        if (target != null && target.isNotEmpty) {
          final val = controller.evalAttr(
            node.attr('value'),
            extra: extraScope,
          );
          controller.setField(target, val);
        }
      case UiActionKind.reset:
        controller.resetToInitial();
      case UiActionKind.play:
        final target =
            node.literalString('target') ?? node.literalString('bind');
        if (target != null && target.isNotEmpty) {
          controller.togglePlay(
            stateName: target,
            step: node.literalNum('step') ?? node.literalNum('stepBy') ?? 2,
            min: node.literalNum('min'),
            max: node.literalNum('max'),
            intervalMs:
                (node.literalNum('intervalMs') ?? node.literalNum('interval'))
                    ?.round() ??
                33,
            disableAnimations: MediaQuery.disableAnimationsOf(context),
          );
        }
      case UiActionKind.pause:
        controller.pausePlayback();
      case UiActionKind.step:
        final target =
            node.literalString('target') ?? node.literalString('bind');
        if (target != null && target.isNotEmpty) {
          controller.stepField(
            target,
            delta:
                node.literalNum('step') ??
                node.literalNum('stepBy') ??
                node.literalNum('delta') ??
                15,
            min: node.literalNum('min'),
            max: node.literalNum('max'),
          );
        }
      case UiActionKind.copy:
        final text = controller.evalString(
          node.attr('value') ?? node.attr('text'),
          extra: extraScope,
        );
        if (text.isNotEmpty) {
          Clipboard.setData(ClipboardData(text: text));
          ScaffoldMessenger.of(context)
              .showSnackBar(buildAppSnackBar(content: const Text('已复制')));
        }
      case UiActionKind.openUrl:
        final url = controller
            .evalString(
              node.attr('href') ?? node.attr('url'),
              extra: extraScope,
            )
            .trim();
        final uri = Uri.tryParse(url);
        if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
          openExternalWebLink(context, url);
        }
      case UiActionKind.submit:
        actions.onSubmit?.call();
      case UiActionKind.followup:
        final prompt = controller.evalString(
          node.attr('prompt') ?? node.attr('value') ?? node.attr('label'),
          fallback: node.textContent ?? '',
          extra: extraScope,
        );
        if (prompt.trim().isNotEmpty) {
          actions.onFollowup?.call(prompt.trim());
        }
      case UiActionKind.toolCall:
        final toolName = node.literalString('tool') ?? '';
        if (toolName.isEmpty) return;
        final rawArgs = controller.evalAttr(
          node.attr('args'),
          extra: extraScope,
        );
        final args = rawArgs is Map
            ? {for (final e in rawArgs.entries) e.key.toString(): e.value}
            : <String, Object?>{};
        final actionId = node.literalString('actionId') ?? node.key;
        actions.onToolCall?.call(actionId, toolName, args);
      case UiActionKind.refreshData:
        actions.onRefreshData?.call();
      case UiActionKind.viewTool:
        final sourceId = controller.evalString(
          node.attr('toolCallId') ?? node.attr('source'),
          extra: extraScope,
        );
        if (sourceId.isNotEmpty) actions.onViewTool?.call(sourceId);
    }
  }

  Widget _buildSegmented(BuildContext context, bool disabled) {
    final bind = node.literalString('bind') ?? '';
    final options = _parseOptions();
    if (options.isEmpty) return const SizedBox.shrink();
    final cur = _optionKey(controller.values[bind] ?? options.first.value);
    final compact =
        controller.evalBool(node.attr('compact'), extra: extraScope) ||
        node.literalString('size')?.toLowerCase() == 'sm';
    final label = controller.evalString(node.attr('label'), extra: extraScope);

    final seg = QiaoyueSegmentedControl<String>(
      value: options.any((o) => o.value == cur) ? cur : options.first.value,
      height: compact ? 34 : 40,
      options: [for (final o in options) (value: o.value, label: o.label)],
      onChanged: disabled || bind.isEmpty
          ? null
          : (v) => controller.setField(bind, v),
    );
    if (label.isEmpty) return seg;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: FontWeight.w500,
            color: context.qy.ink2,
          ),
        ),
        const SizedBox(height: 6),
        seg,
      ],
    );
  }

  Widget _buildChoice(BuildContext context, bool disabled) {
    final qy = context.qy;
    final bind = node.literalString('bind') ?? '';
    final isFollowup =
        controller.evalBool(node.attr('followup'), extra: extraScope) ||
        node.literalString('action')?.toLowerCase() == 'followup' ||
        bind.isEmpty;
    final multi = node.literalBool('multiple') || node.literalBool('multi');
    final options = _parseOptions();
    final label = controller.evalString(node.attr('label'), extra: extraScope);

    final curRaw = bind.isEmpty ? null : controller.values[bind];
    final selectedSet = <String>{
      if (curRaw is List)
        for (final x in curRaw) _optionKey(x)
      else if (curRaw != null)
        _optionKey(curRaw),
    };

    final chips = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final opt in options)
          Material(
            color: !isFollowup && selectedSet.contains(opt.value)
                ? qy.ink
                : qy.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: !isFollowup && selectedSet.contains(opt.value)
                    ? qy.ink
                    : qy.line,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: disabled
                  ? null
                  : () {
                      if (isFollowup) {
                        actions.onFollowup?.call(opt.value);
                      } else if (multi) {
                        final next = Set<String>.of(selectedSet);
                        if (!next.remove(opt.value)) next.add(opt.value);
                        controller.setField(bind, next.toList());
                      } else {
                        controller.setField(bind, opt.value);
                      }
                    },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        opt.label,
                        style: TextStyle(
                          fontSize: 13,
                          height: 18 / 13,
                          fontWeight:
                              !isFollowup && selectedSet.contains(opt.value)
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: !isFollowup && selectedSet.contains(opt.value)
                              ? qy.onInkBtn
                              : qy.ink,
                        ),
                      ),
                      if (isFollowup) ...[
                        const SizedBox(width: 5),
                        QiaoyueIcon(
                          QiaoyueIcons.arrowRight,
                          size: 12,
                          color: qy.ink2,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    if (label.isEmpty) return chips;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: FontWeight.w500,
            color: qy.ink2,
          ),
        ),
        const SizedBox(height: 8),
        chips,
      ],
    );
  }

  Widget _buildCheckbox(BuildContext context, bool disabled) {
    final qy = context.qy;
    final bind = node.literalString('bind') ?? '';
    final label = controller.evalString(
      node.attr('label'),
      fallback: node.textContent ?? bind,
      extra: extraScope,
    );
    final description = controller
        .evalString(node.attr('description'), extra: extraScope)
        .trim();
    final meta = controller
        .evalString(node.attr('meta'), extra: extraScope)
        .trim();
    final itemValAttr = node.attr('value');
    final itemVal = itemValAttr == null
        ? null
        : _optionKey(controller.evalAttr(itemValAttr, extra: extraScope));
    final curRaw = controller.values[bind];
    final isListMode = itemVal != null && itemVal.isNotEmpty;
    final listItems = isListMode
        ? <String>[
            if (curRaw is List)
              for (final e in curRaw) _optionKey(e)
            else if (curRaw != null && curRaw.toString().isNotEmpty)
              _optionKey(curRaw),
          ]
        : const <String>[];
    final checked = isListMode ? listItems.contains(itemVal) : curRaw == true;

    void handleToggle() {
      if (isListMode) {
        final next = List<String>.of(listItems);
        if (!next.remove(itemVal)) next.add(itemVal);
        controller.setField(bind, next);
      } else {
        controller.setField(bind, !checked);
      }
    }

    return Semantics(
      checked: checked,
      enabled: !disabled,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: disabled || bind.isEmpty ? null : handleToggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: description.isEmpty
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: description.isEmpty ? 0 : 2),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: checked ? qy.ink : qy.surface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: checked ? qy.ink : qy.outline,
                        width: 1.5,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: checked
                        ? QiaoyueIcon(
                            QiaoyueIcons.confirm,
                            size: 13,
                            color: qy.onInkBtn,
                          )
                        : null,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          color: disabled ? qy.disFg : qy.ink,
                        ),
                      ),
                      if (description.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          description,
                          style: TextStyle(
                            fontSize: 12,
                            height: 17 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(
                    meta,
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSwitch(BuildContext context, bool disabled) {
    final qy = context.qy;
    final bind = node.literalString('bind') ?? '';
    final label = controller.evalString(
      node.attr('label'),
      fallback: bind,
      extra: extraScope,
    );
    final description = controller
        .evalString(node.attr('description'), extra: extraScope)
        .trim();
    final checked = controller.values[bind] == true;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    color: disabled ? qy.disFg : qy.ink,
                  ),
                ),
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12,
                      height: 17 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          // 规范 02：生成式 UI 内的开关激活轨道用 ink，不与活跃流式茜色冲突
          AppElasticSwitch(
            value: checked,
            onChanged: disabled || bind.isEmpty
                ? null
                : (v) => controller.setField(bind, v),
            trackColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) return qy.ink;
              return qy.outline;
            }),
            thumbColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) return qy.onInkBtn;
              return qy.surface;
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildRadioGroup(BuildContext context, bool disabled) {
    final qy = context.qy;
    final bind = node.literalString('bind') ?? '';
    final label = controller.evalString(node.attr('label'), extra: extraScope);
    final requiredField = node.literalBool('required');
    if (bind.isNotEmpty && requiredField) {
      controller.registerValidationRule(
        UiFieldValidationRule(name: bind, label: label, requiredField: true),
      );
    }
    final options = _parseOptions();
    final cur = controller.values[bind] == null
        ? null
        : _optionKey(controller.values[bind]);
    final err = controller.fieldErrors[bind];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty) ...[
          _FieldLabelRow(label: label, requiredField: requiredField),
          const SizedBox(height: 8),
        ],
        Container(
          decoration: BoxDecoration(
            color: qy.bg,
            borderRadius: AppRadius.controlAll,
            border: Border.all(color: err != null ? qy.errBorder : qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < options.length; i++) ...[
                if (i > 0) const QiaoyueDashedDivider(),
                InkWell(
                  onTap: disabled || bind.isEmpty
                      ? null
                      : () => controller.setField(bind, options[i].value),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 52),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: cur == options[i].value
                                    ? qy.ink
                                    : qy.outline,
                                width: 1.5,
                              ),
                            ),
                            alignment: Alignment.center,
                            child: cur == options[i].value
                                ? Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: qy.ink,
                                    ),
                                  )
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  options[i].label,
                                  style: TextStyle(
                                    fontSize: 14,
                                    height: 20 / 14,
                                    fontWeight: cur == options[i].value
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: disabled ? qy.disFg : qy.ink,
                                  ),
                                ),
                                if (options[i].subtitle != null &&
                                    options[i].subtitle!.isNotEmpty)
                                  Text(
                                    options[i].subtitle!,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 17 / 12,
                                      color: qy.ink2,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (err != null) _FieldErrorLine(message: err),
      ],
    );
  }

  List<_UiOption> _parseOptions() {
    final raw = controller.evalAttr(
      node.attr('options') ?? node.attr('items'),
      extra: extraScope,
    );
    final result = <_UiOption>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is String && item.trim().isNotEmpty) {
          final v = _optionKey(item);
          result.add(_UiOption(value: v, label: item.trim()));
        } else if (item is num && item.isFinite) {
          final v = _optionKey(item);
          result.add(_UiOption(value: v, label: v));
        } else if (item is Map) {
          final rawVal = item['value'] ?? item['id'] ?? item['label'];
          final v = _optionKey(rawVal);
          final l = (item['label'] ?? item['title'] ?? v).toString();
          final sub = (item['subtitle'] ?? item['description'])?.toString();
          if (v.isNotEmpty) {
            result.add(_UiOption(value: v, label: l, subtitle: sub));
          }
        }
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      for (final s in raw.split(',')) {
        final t = s.trim();
        if (t.isNotEmpty) result.add(_UiOption(value: _optionKey(t), label: t));
      }
    }
    if (result.isEmpty) {
      final bind = node.literalString('bind');
      final decl = bind == null ? null : controller.doc.stateByName(bind);
      if (decl != null) {
        for (final opt in decl.options) {
          result.add(_UiOption(value: _optionKey(opt), label: opt));
        }
      }
    }
    return result;
  }
}

class _UiSelectControl extends StatefulWidget {
  const _UiSelectControl({
    required this.node,
    required this.controller,
    required this.options,
    required this.disabled,
    required this.extraScope,
  });

  final UiNode node;
  final UiBlockController controller;
  final List<_UiOption> options;
  final bool disabled;
  final Map<String, Object?> extraScope;

  @override
  State<_UiSelectControl> createState() => _UiSelectControlState();
}

class _UiSelectControlState extends State<_UiSelectControl> {
  final _menuCtrl = MenuController();

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final bind = widget.node.literalString('bind') ?? '';
    final label = widget.controller.evalString(
      widget.node.attr('label'),
      extra: widget.extraScope,
    );
    final placeholder = widget.controller.evalString(
      widget.node.attr('placeholder'),
      fallback: '选择一项',
      extra: widget.extraScope,
    );
    final requiredField = widget.node.literalBool('required');
    if (bind.isNotEmpty && requiredField) {
      widget.controller.registerValidationRule(
        UiFieldValidationRule(name: bind, label: label, requiredField: true),
      );
    }
    final curVal = widget.controller.values[bind] == null
        ? null
        : _optionKey(widget.controller.values[bind]);
    final curOpt = widget.options.cast<_UiOption?>().firstWhere(
      (o) => o?.value == curVal,
      orElse: () => null,
    );
    final err = widget.controller.fieldErrors[bind];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty) ...[
          _FieldLabelRow(label: label, requiredField: requiredField),
          const SizedBox(height: 6),
        ],
        AppMenuAnchor(
          controller: _menuCtrl,
          menuChildren: [
            for (final opt in widget.options)
              MenuItemButton(
                onPressed: () {
                  widget.controller.setField(bind, opt.value);
                  _menuCtrl.close();
                },
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        opt.label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: opt.value == curVal
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    if (opt.value == curVal)
                      QiaoyueIcon(
                        QiaoyueIcons.confirm,
                        size: 15,
                        color: qy.ink,
                      ),
                  ],
                ),
              ),
          ],
          builder: (context, menuController, _) => Material(
            color: widget.disabled ? qy.disBg : qy.surface,
            shape: RoundedRectangleBorder(
              borderRadius: AppRadius.innerAll,
              side: BorderSide(color: err != null ? qy.errBorder : qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.disabled || widget.options.isEmpty
                  ? null
                  : () => menuController.isOpen
                        ? menuController.close()
                        : menuController.open(),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight:
                      widget.controller.evalBool(
                        widget.node.attr('compact'),
                        extra: widget.extraScope,
                      )
                      ? 36
                      : 44,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          curOpt?.label ?? placeholder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            color: curOpt != null ? qy.ink : qy.ink2,
                          ),
                        ),
                      ),
                      QiaoyueIcon(
                        QiaoyueIcons.dropdown,
                        size: 16,
                        color: qy.ink2,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (err != null) _FieldErrorLine(message: err),
      ],
    );
  }
}

class _UiTextInputControl extends StatefulWidget {
  const _UiTextInputControl({
    required this.node,
    required this.controller,
    required this.disabled,
    required this.multiline,
    required this.extraScope,
  });

  final UiNode node;
  final UiBlockController controller;
  final bool disabled;
  final bool multiline;
  final Map<String, Object?> extraScope;

  @override
  State<_UiTextInputControl> createState() => _UiTextInputControlState();
}

class _UiTextInputControlState extends State<_UiTextInputControl> {
  late final TextEditingController _textCtrl;
  String _bind = '';

  @override
  void initState() {
    super.initState();
    _bind = widget.node.literalString('bind') ?? '';
    final initial = _bind.isEmpty
        ? ''
        : UiBlockController.formatValue(widget.controller.values[_bind]);
    _textCtrl = TextEditingController(text: initial);
  }

  @override
  void didUpdateWidget(covariant _UiTextInputControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind = widget.node.literalString('bind') ?? '';
    final external = _bind.isEmpty
        ? ''
        : UiBlockController.formatValue(widget.controller.values[_bind]);
    if (external != _textCtrl.text) {
      _textCtrl.value = TextEditingValue(
        text: external,
        selection: TextSelection.collapsed(offset: external.length),
      );
    }
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final label = widget.controller.evalString(
      widget.node.attr('label'),
      extra: widget.extraScope,
    );
    final placeholder = widget.controller.evalString(
      widget.node.attr('placeholder'),
      extra: widget.extraScope,
    );
    final requiredField = widget.node.literalBool('required');
    final maxLen = widget.node.literalNum('maxLength')?.toInt();
    final minLen = widget.node.literalNum('minLength')?.toInt();
    final minVal = widget.controller.evalNum(
      widget.node.attr('min'),
      extra: widget.extraScope,
    );
    final maxVal = widget.controller.evalNum(
      widget.node.attr('max'),
      extra: widget.extraScope,
    );
    final pattern = widget.node.literalString('pattern');
    final validationMessage = widget.node.literalString('validationMessage');
    final unit = widget.controller
        .evalString(widget.node.attr('unit'), extra: widget.extraScope)
        .trim();
    final hint = widget.controller
        .evalString(widget.node.attr('hint'), extra: widget.extraScope)
        .trim();
    final inputType =
        (widget.node.literalString('inputType') ??
                widget.node.literalString('type') ??
                'text')
            .toLowerCase();

    if (_bind.isNotEmpty) {
      widget.controller.registerValidationRule(
        UiFieldValidationRule(
          name: _bind,
          label: label,
          requiredField: requiredField,
          pattern: pattern,
          validationMessage: validationMessage,
          minLength: minLen,
          maxLength: maxLen,
          minValue: minVal,
          maxValue: maxVal,
        ),
      );
    }
    final err = widget.controller.fieldErrors[_bind];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty) ...[
          _FieldLabelRow(label: label, requiredField: requiredField),
          const SizedBox(height: 6),
        ],
        TextField(
          controller: _textCtrl,
          enabled: !widget.disabled,
          minLines: widget.multiline ? 2 : 1,
          maxLines: widget.multiline ? 6 : 1,
          maxLength: maxLen,
          keyboardType: widget.multiline
              ? TextInputType.multiline
              : (inputType == 'number'
                    ? const TextInputType.numberWithOptions(
                        decimal: true,
                        signed: true,
                      )
                    : TextInputType.text),
          style: inputType == 'number'
              ? QiaoyueTypography.mono(fontSize: 14, height: 20, color: qy.ink)
              : TextStyle(fontSize: 14, height: 20 / 14, color: qy.ink),
          decoration: InputDecoration(
            hintText: placeholder.isEmpty ? null : placeholder,
            hintStyle: TextStyle(fontSize: 13, color: qy.ink2),
            suffixText: unit.isEmpty ? null : unit,
            suffixStyle: TextStyle(fontSize: 12, color: qy.ink2),
            helperText: hint.isEmpty ? null : hint,
            helperStyle: TextStyle(fontSize: 11, color: qy.ink2),
            counterText: widget.multiline && maxLen != null
                ? '${_textCtrl.text.length} / $maxLen'
                : '',
            counterStyle: QiaoyueTypography.mono(
              fontSize: 11,
              height: 15,
              color: qy.ink2,
            ),
            filled: true,
            fillColor: widget.disabled ? qy.disBg : qy.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 11,
            ),
            border: OutlineInputBorder(
              borderRadius: AppRadius.innerAll,
              borderSide: BorderSide(
                color: err != null ? qy.errBorder : qy.line,
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: AppRadius.innerAll,
              borderSide: BorderSide(
                color: err != null ? qy.errBorder : qy.line,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: AppRadius.innerAll,
              borderSide: BorderSide(color: err != null ? qy.err : qy.ink),
            ),
          ),
          onChanged: (v) {
            if (_bind.isEmpty) return;
            final val = inputType == 'number'
                ? (double.tryParse(v.trim()) ?? v)
                : v;
            widget.controller.setField(_bind, val, clampNumeric: false);
            if (widget.multiline && maxLen != null) setState(() {});
          },
        ),
        if (err != null) _FieldErrorLine(message: err),
      ],
    );
  }
}

class _FieldLabelRow extends StatelessWidget {
  const _FieldLabelRow({required this.label, required this.requiredField});

  final String label;
  final bool requiredField;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Row(
      children: [
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              height: 18 / 13,
              fontWeight: FontWeight.w500,
              color: qy.ink2,
            ),
          ),
        ),
        if (requiredField) ...[
          const SizedBox(width: 3),
          Text(
            '*',
            style: TextStyle(
              fontSize: 13,
              height: 18 / 13,
              fontWeight: FontWeight.w600,
              color: qy.accent,
            ),
          ),
        ],
      ],
    );
  }
}

class _FieldErrorLine extends StatelessWidget {
  const _FieldErrorLine({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.warning, size: 13, color: qy.err),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12, height: 16 / 12, color: qy.err),
            ),
          ),
        ],
      ),
    );
  }
}
