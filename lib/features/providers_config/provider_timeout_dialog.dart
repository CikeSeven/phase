import 'package:flutter/material.dart';

import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/provider_gateway.dart';

/// 服务商级请求超时配置弹窗（首字、流式空闲、连接）。
class ProviderTimeoutDialog extends StatefulWidget {
  const ProviderTimeoutDialog({required this.initialConfig, super.key});

  final ProviderTimeoutConfig initialConfig;

  @override
  State<ProviderTimeoutDialog> createState() => _ProviderTimeoutDialogState();
}

class _ProviderTimeoutDialogState extends State<ProviderTimeoutDialog> {
  late final _firstByteController = TextEditingController(
    text: widget.initialConfig.firstByteTimeoutSeconds?.toString() ?? '',
  );
  late final _chunkIdleController = TextEditingController(
    text: widget.initialConfig.chunkIdleTimeoutSeconds?.toString() ?? '',
  );
  late final _connectController = TextEditingController(
    text: widget.initialConfig.connectTimeoutSeconds?.toString() ?? '',
  );
  String? _error;

  bool get _hasAnyInput =>
      _firstByteController.text.trim().isNotEmpty ||
      _chunkIdleController.text.trim().isNotEmpty ||
      _connectController.text.trim().isNotEmpty;

  @override
  void dispose() {
    _firstByteController.dispose();
    _chunkIdleController.dispose();
    _connectController.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    setState(() => _error = null);
  }

  void _resetToDefaults() {
    setState(() {
      _firstByteController.clear();
      _chunkIdleController.clear();
      _connectController.clear();
      _error = null;
    });
  }

  void _save() {
    final firstByte = parseProviderTimeoutSeconds(
      _firstByteController.text,
      label: '首字超时',
      maxSeconds: ProviderTimeoutConfig.maxFirstByteTimeoutSeconds,
    );
    if (firstByte.error != null) {
      setState(() => _error = firstByte.error);
      return;
    }

    final chunkIdle = parseProviderTimeoutSeconds(
      _chunkIdleController.text,
      label: '流式空闲超时',
      maxSeconds: ProviderTimeoutConfig.maxChunkIdleTimeoutSeconds,
    );
    if (chunkIdle.error != null) {
      setState(() => _error = chunkIdle.error);
      return;
    }

    final connect = parseProviderTimeoutSeconds(
      _connectController.text,
      label: '连接超时',
      maxSeconds: ProviderTimeoutConfig.maxConnectTimeoutSeconds,
    );
    if (connect.error != null) {
      setState(() => _error = connect.error);
      return;
    }

    Navigator.of(context).pop(
      ProviderTimeoutConfig(
        connectTimeoutSeconds: connect.value,
        firstByteTimeoutSeconds: firstByte.value,
        chunkIdleTimeoutSeconds: chunkIdle.value,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );

    return AppDialog(
      title: '超时设置',
      icon: QiaoyueIcons.timedOut,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QiaoyueFieldLabel('首字超时（秒）'),
          TextField(
            key: const ValueKey('timeout-first-byte-input'),
            controller: _firstByteController,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            style: monoStyle,
            decoration: const InputDecoration(
              hintText:
                  '默认（${ProviderTimeoutConfig.defaultFirstByteTimeoutSeconds}）',
              suffixText: '秒',
            ),
            onChanged: _onChanged,
          ),
          const SizedBox(height: 14),
          const QiaoyueFieldLabel('流式空闲超时（秒）'),
          TextField(
            key: const ValueKey('timeout-chunk-idle-input'),
            controller: _chunkIdleController,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            style: monoStyle,
            decoration: const InputDecoration(
              hintText:
                  '默认（${ProviderTimeoutConfig.defaultChunkIdleTimeoutSeconds}）',
              suffixText: '秒',
            ),
            onChanged: _onChanged,
          ),
          const SizedBox(height: 14),
          const QiaoyueFieldLabel('连接超时（秒）'),
          TextField(
            key: const ValueKey('timeout-connect-input'),
            controller: _connectController,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            style: monoStyle,
            decoration: const InputDecoration(
              hintText:
                  '默认（${ProviderTimeoutConfig.defaultConnectTimeoutSeconds}）',
              suffixText: '秒',
            ),
            onChanged: _onChanged,
            onSubmitted: (_) => _save(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Semantics(liveRegion: true, child: QiaoyueFieldError(_error!)),
          ],
        ],
      ),
      actions: [
        if (_hasAnyInput)
          TextButton(
            key: const ValueKey('reset-timeout-config'),
            onPressed: _resetToDefaults,
            child: const Text('恢复默认'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirm-timeout-config'),
          onPressed: _save,
          child: const Text('应用'),
        ),
      ],
    );
  }
}
