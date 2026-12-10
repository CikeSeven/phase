import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../mcp/mcp_secret_request.dart';
import '../../core/widgets/icons/icons.dart';

/// 聊天内 MCP 安全凭据输入底板。
///
/// 输入：宿主挂起工具调用生成的 [McpSecretInputRequest]（仅含字段描述，不含明文）。
/// 输出：通过路由返回值返回 [McpSecretInputResult]，由宿主直接加密落盘，不回传模型。
/// 副作用：无直接存储或网络写入；表单销毁时释放全部文本控制器。
class McpSecretInputSheet extends StatefulWidget {
  const McpSecretInputSheet({required this.request, super.key});

  final McpSecretInputRequest request;

  @override
  State<McpSecretInputSheet> createState() => _McpSecretInputSheetState();
}

class _McpSecretInputSheetState extends State<McpSecretInputSheet> {
  late final List<TextEditingController> _controllers;
  late final List<bool> _visible;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controllers = [
      for (var i = 0; i < widget.request.fields.length; i++)
        TextEditingController(),
    ];
    _visible = List<bool>.filled(widget.request.fields.length, false);
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _submit() {
    String? bearer;
    final headers = <String, String>{};
    final envSecrets = <String, String>{};
    var hasValue = false;

    for (var i = 0; i < widget.request.fields.length; i++) {
      final field = widget.request.fields[i];
      final value = _controllers[i].text.trim();
      if (value.isEmpty) continue;
      hasValue = true;
      switch (field.kind) {
        case McpSecretFieldKind.bearer:
          bearer = value;
        case McpSecretFieldKind.header:
          headers[field.key] = value;
        case McpSecretFieldKind.env:
          envSecrets[field.key] = value;
      }
    }

    if (!hasValue) {
      setState(() => _error = '请至少填写一项凭据，或点击取消');
      return;
    }

    FocusScope.of(context).unfocus();
    Navigator.of(context).pop(
      McpSecretInputResult(
        submitted: true,
        bearer: bearer,
        headers: headers,
        envSecrets: envSecrets,
      ),
    );
  }

  void _cancel() {
    FocusScope.of(context).unfocus();
    Navigator.of(context).pop(const McpSecretInputResult.cancelled());
  }

  String _kindMeta(McpSecretField field) => switch (field.kind) {
    McpSecretFieldKind.bearer => 'Authorization · Bearer 令牌',
    McpSecretFieldKind.header => 'HTTP 请求头 · ${field.key}',
    McpSecretFieldKind.env => '环境变量 · ${field.key}',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 13.5,
      height: 20,
      color: qy.ink,
      tabular: false,
    );

    return AppSheet(
      title: '配置 ${widget.request.serverName} 凭据',
      subtitle: widget.request.prompt ?? '输入内容将直接加密写入本地安全存储，仅向模型同步已配置的字段名。',
      fitContent: true,
      scrollableChild: false,
      footer: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              key: const ValueKey('mcp-secret-cancel'),
              style: AppControlStyle.secondaryOutlined(context),
              onPressed: _cancel,
              child: const Text('取消'),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: const ValueKey('mcp-secret-submit'),
              style: AppControlStyle.inkPrimary(context),
              onPressed: _submit,
              icon: const QiaoyueIcon(QiaoyueIcons.lock, size: 17),
              label: const Text('安全保存'),
            ),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < widget.request.fields.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.m),
            () {
              final field = widget.request.fields[i];
              final visible = _visible[i];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: QiaoyueFieldLabel(
                          field.label,
                          requiredField: !field.alreadyConfigured,
                        ),
                      ),
                      if (field.alreadyConfigured)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '已保存',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: qy.ready,
                            ),
                          ),
                        ),
                    ],
                  ),
                  TextField(
                    key: ValueKey(
                      'mcp-secret-field-${field.kind.name}-${field.key}',
                    ),
                    controller: _controllers[i],
                    obscureText: !visible,
                    enableSuggestions: false,
                    autocorrect: false,
                    style: monoStyle,
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    textInputAction: i == widget.request.fields.length - 1
                        ? TextInputAction.done
                        : TextInputAction.next,
                    onSubmitted: i == widget.request.fields.length - 1
                        ? (_) => _submit()
                        : null,
                    decoration: InputDecoration(
                      hintText: field.alreadyConfigured
                          ? '已保存 · 留空保持不变'
                          : (field.hint ?? '输入凭据值'),
                      suffixIcon: IconButton(
                        tooltip: visible ? '隐藏凭据' : '显示凭据',
                        onPressed: () =>
                            setState(() => _visible[i] = !_visible[i]),
                        icon: QiaoyueAnimatedIcon.trigger(
                          QiaoyueMotions.blink,
                          trigger: visible,
                          icon: visible
                              ? QiaoyueIcons.hide
                              : QiaoyueIcons.preview,
                          size: 18,
                          color: qy.ink2,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _kindMeta(field),
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                      tabular: false,
                    ),
                  ),
                ],
              );
            }(),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.s),
            QiaoyueFieldError(_error!),
          ],
          const SizedBox(height: AppSpacing.m),
          Row(
            children: [
              QiaoyueIcon(QiaoyueIcons.lock, size: 14, color: qy.ink2),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '密钥仅由系统安全存储加密保存，不写入聊天记录或工具日志。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
