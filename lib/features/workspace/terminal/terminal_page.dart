import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/app_scaffold.dart';
import 'interactive_terminal_view.dart';
import 'terminal_session.dart';
import 'terminal_session_controller.dart';

/// 从「设置 → 工作区」独立打开的本地交互终端页。
class TerminalPage extends ConsumerStatefulWidget {
  const TerminalPage({super.key});

  @override
  ConsumerState<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends ConsumerState<TerminalPage> {
  static const _sessionId = 'settings_workspace_terminal';
  late final TerminalSession _session;

  @override
  void initState() {
    super.initState();
    _session = ref
        .read(terminalSessionControllerProvider.notifier)
        .ensureSession(id: _sessionId);
  }

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: '工作区终端',
      body: SafeArea(
        top: false,
        child: InteractiveTerminalView(
          session: _session,
          autofocus: true,
          onRestart: () => unawaited(
            ref
                .read(terminalSessionControllerProvider.notifier)
                .restartSession(_sessionId),
          ),
          onClose: () {
            unawaited(
              ref
                  .read(terminalSessionControllerProvider.notifier)
                  .closeSession(_sessionId),
            );
            Navigator.of(context).maybePop();
          },
        ),
      ),
    );
  }
}
