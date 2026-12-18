import '../../../data/models/message_part.dart';
import '../../../data/models/tool_call_record.dart';

/// 循环宿主：负责真实 IO（模型流、落库、工具执行），Loop 只决定顺序。
///
/// 「一次运行怎样推进」只有这一处实现；IO 与状态各自可测。
abstract interface class AgentLoopHost {
  /// 一轮模型请求；返回本轮完整内容与工具调用。
  ///
  /// 创建助手消息、节流落库、错误映射都由宿主完成。
  Future<StreamedTurn> streamTurn();

  /// 执行一次工具调用（含确认与状态记录）。
  Future<ExecutedTool> executeTool(ToolCall call, StreamedTurn turn);

  /// 本轮工具结果已回填，记录当前位置并开始下一轮。
  Future<void> finishTurn(StreamedTurn turn);

  /// 运行结束（含停止、失败与轮次上限）。
  Future<void> finish(AgentFinishReason reason);

  /// 当前是否已被用户停止。
  bool get isCancelled;
}

/// 一轮模型响应：内容块、工具调用与终态。
class StreamedTurn {
  const StreamedTurn({
    required this.messageId,
    required this.parts,
    required this.toolCalls,
    this.cancelled = false,
    this.steered = false,
    this.failed = false,
    this.finishReason,
  });

  final String messageId;

  /// 已收口的内容块（含引用工具记录的 ToolCallPart）。
  final List<MessagePart> parts;

  final List<ToolCall> toolCalls;

  /// 本轮有可见内容（正文、思考、附件、原生搜索或工具调用）。
  bool get hasVisibleContent =>
      parts.any((part) => part is! ProviderPart || part.isNativeWebSearch);

  /// 本轮被用户停止。
  final bool cancelled;

  /// 本轮因用户发送引导消息而软打断，循环继续进入下一轮注入引导。
  final bool steered;

  /// 本轮以错误结束（模型或存储），不再进入工具调度。
  final bool failed;

  final AgentFinishReason? finishReason;
}

/// 模型提出的一次调用；参数组装完成后才交给执行器。
class ToolCall {
  const ToolCall({
    required this.callId,
    required this.toolName,
    required this.arguments,
    this.originalArgumentsJson,
    this.argumentsError,
    this.providerData,
    this.recordId,
  });

  /// 模型协议自己的调用 id，用于回填与配对。
  final String callId;
  final String toolName;
  final Map<String, dynamic> arguments;
  final String? originalArgumentsJson;

  /// 参数 JSON 不完整或格式错误时的原因：如实反馈给模型，不从文本猜命令。
  final String? argumentsError;

  final Map<String, dynamic>? providerData;
  final String? recordId;
}

/// 一次工具执行的结果（已落库）。
class ExecutedTool {
  const ExecutedTool({
    required this.callId,
    required this.content,
    required this.isError,
    this.record,
    this.messageId,
    this.finishRun = false,
  });

  final String callId;
  final String content;
  final bool isError;

  /// 工具记录；参数错误等未执行的情况也可能有记录。
  final ToolCallRecord? record;

  /// 已保存的结果消息 id。
  final String? messageId;

  /// 宿主确认本阶段已结束，不再为收尾消耗额外模型轮。
  final bool finishRun;
}

/// 循环结束原因。
enum AgentFinishReason { completed, cancelled, turnLimit }

/// 单循环：模型调用 → 工具执行 → 结果回填 → 下一轮。
///
/// 聊天（无工具）与工具任务走同一条循环，每次运行有独立状态。
class AgentLoop {
  AgentLoop(
    this._host, {
    this.maxTurns,
    this.continueAfterAnswer,
    this.hasPendingSteering,
    this.skipTool,
  });

  final AgentLoopHost _host;

  /// 本次驱动剩余的轮次；null 不限轮次，非正数表示已耗尽。
  final int? maxTurns;
  final Future<bool> Function()? continueAfterAnswer;

  /// 非消费式嗅探：是否有待注入的用户引导消息。
  final bool Function()? hasPendingSteering;

  /// 收到引导消息后，跳过当前批次尚未执行的工具并补齐闭合结果记录。
  final Future<void> Function(ToolCall call, StreamedTurn turn)? skipTool;

  bool get _hasSteering => hasPendingSteering?.call() ?? false;

  Future<void> run() async {
    var turns = 0;
    while (!_host.isCancelled && (maxTurns == null || turns < maxTurns!)) {
      turns++;
      final turn = await _host.streamTurn();
      if (_host.isCancelled || turn.cancelled) {
        return _host.finish(AgentFinishReason.cancelled);
      }
      if (turn.steered) {
        // 软打断后立即进入下一轮消费引导消息，不消耗本次轮次上限。
        turns = 0;
        await _host.finishTurn(turn);
        continue;
      }
      if (turn.failed) {
        return _host.finish(turn.finishReason ?? AgentFinishReason.completed);
      }
      if (turn.toolCalls.isEmpty) {
        if (_hasSteering) {
          turns = 0;
          await _host.finishTurn(turn);
          continue;
        }
        if (await continueAfterAnswer?.call() ?? false) {
          await _host.finishTurn(turn);
          continue;
        }
        return _host.finish(AgentFinishReason.completed);
      }

      var finishAfterTools = false;
      var steeredMidBatch = false;
      // 一轮多个调用按顺序串行执行，结果按原调用配对回填；
      // 收到引导消息时等当前工具完成后跳过剩余工具并补齐取消回执。
      for (var index = 0; index < turn.toolCalls.length; index++) {
        if (_host.isCancelled) {
          return _host.finish(AgentFinishReason.cancelled);
        }
        if (_hasSteering && skipTool != null) {
          steeredMidBatch = true;
          for (var rest = index; rest < turn.toolCalls.length; rest++) {
            if (_host.isCancelled) {
              return _host.finish(AgentFinishReason.cancelled);
            }
            await skipTool!(turn.toolCalls[rest], turn);
          }
          finishAfterTools = false;
          break;
        }
        final result = await _host.executeTool(turn.toolCalls[index], turn);
        finishAfterTools |= result.finishRun && !result.isError;
      }

      if (_host.isCancelled) {
        return _host.finish(AgentFinishReason.cancelled);
      }
      await _host.finishTurn(turn);
      if (steeredMidBatch || _hasSteering) {
        turns = 0;
        continue;
      }
      if (finishAfterTools) {
        return _host.finish(
          _host.isCancelled
              ? AgentFinishReason.cancelled
              : AgentFinishReason.completed,
        );
      }
    }
    if (_host.isCancelled) {
      return _host.finish(AgentFinishReason.cancelled);
    }
    return _host.finish(AgentFinishReason.turnLimit);
  }
}
