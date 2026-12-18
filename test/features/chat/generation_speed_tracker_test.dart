import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/generation_speed.dart';
import 'package:phase/data/models/model_request_record.dart';
import 'package:phase/data/models/token_usage.dart';
import 'package:phase/features/chat/runtime/generation_speed_tracker.dart';

class _FakeClock {
  int ms = 0;
  int call() => ms;
  void advance(int deltaMs) => ms += deltaMs;
}

/// 确定性测试分词器：每 4 个字符计 1 个 token，避免依赖原生动态库。
int _fixedTokenCounter(String text) =>
    text.isEmpty ? 0 : (text.length / 4).ceil();

void main() {
  group('GenerationSpeedTracker 四协议测速', () {
    test('OpenAI Completions 正常流式：剔除 TTFT，实时 BPE 估算并在收口校准为服务端用量', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiCompletions,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
        requestId: 'req-1',
        runId: 'run-1',
        initialModelId: 'deepseek-chat',
      )..start();

      // 800ms TTFT 等待期无任何输出
      clock.advance(800);
      expect(tracker.hasFirstOutput, isFalse);
      expect(tracker.liveSnapshot(), isNull);

      // 首字到达（t = 800ms）
      tracker.onChunk(const PartStart(partId: 'text_0', kind: PartKind.text));
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: 'hello world test '),
      );
      expect(tracker.hasFirstOutput, isTrue);
      // 刚到达未满 250ms 观察窗，不吐尖峰
      expect(tracker.liveSnapshot(), isNull);

      // 流式输出 1000ms（含思考 + 工具参数）
      clock.advance(500);
      tracker.onChunk(
        const ReasoningDelta(
          partId: 'reasoning_0',
          text: 'thinking step one two ',
        ),
      );
      tracker.onChunk(
        const ToolCallDelta(
          partId: 'tool_0',
          callId: 'call_1',
          toolName: 'read_file',
          argumentsFragment: '{"path":"lib/main.dart"}',
        ),
      );
      // 重复推送相同 toolName 不应重复计数
      tracker.onChunk(
        const ToolCallDelta(
          partId: 'tool_0',
          callId: 'call_1',
          toolName: 'read_file',
          argumentsFragment: '',
        ),
      );

      final live = tracker.liveSnapshot();
      expect(live, isNotNull);
      expect(live!.isStreaming, isTrue);
      expect(live.tokenSource, OutputTokenSource.estimated);
      expect(live.firstTokenLatencyMs, 800);
      expect(live.decodeDurationMs, 500);
      expect(live.tokensPerSecond, greaterThan(0));

      // t = 2800ms（纯解码耗时 2000ms）收到最终服务端用量
      clock.advance(1500);
      const usage = TokenUsage(
        promptTokens: 120,
        outputTokens: 160,
        reasoningTokens: 40,
        totalTokens: 280,
      );
      tracker.onChunk(const UsageChunk(usage: usage));
      tracker.onChunk(const ResponseEnd(complete: true));

      final timing = tracker.finish(finalUsage: usage, responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.firstTokenLatencyMs, 800);
      expect(timing.decodeDurationMs, 2000);
      expect(timing.totalDurationMs, 2800);
      expect(timing.effectiveDurationMs, 2000);
      expect(timing.durationBasis, GenerationDurationBasis.decode);
      expect(timing.outputTokens, 160);
      expect(timing.reasoningTokens, 40);
      expect(timing.tokenSource, OutputTokenSource.reported);
      expect(timing.tokensPerSecond, closeTo(80.0, 0.01));
    });

    test('OpenAI Completions 降级关闭 stream_options 无 usage 时自动回退本地估算', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiCompletions,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      clock.advance(400);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'abcdefgh'));
      clock.advance(1000);
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: '12345678abcdefgh12345678'),
      );
      clock.advance(1000);

      final timing = tracker.finish(responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.tokenSource, OutputTokenSource.estimated);
      expect(timing.durationBasis, GenerationDurationBasis.decode);
      expect(timing.effectiveDurationMs, 2000);
      expect(timing.outputTokens, timing.localOutputTokens);
      expect(timing.tokensPerSecond, closeTo(timing.outputTokens / 2.0, 0.01));
    });

    test('单块整包缓冲响应（1 帧吐完、解码间隔极短）改用整请求耗时防止假高尖峰', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiCompletions,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      // 网关缓冲 2000ms 后 5ms 内单帧倒出全部内容
      clock.advance(2000);
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: 'buffered full reply payload'),
      );
      clock.advance(5);
      const usage = TokenUsage(outputTokens: 100);
      tracker.onChunk(const UsageChunk(usage: usage));

      final timing = tracker.finish(finalUsage: usage, responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.durationBasis, GenerationDurationBasis.total);
      expect(timing.effectiveDurationMs, 2005);
      expect(timing.tokensPerSecond, closeTo(100 * 1000 / 2005, 0.1));
    });

    test('OpenAI Responses 静默隐藏推理主导（无可见思考流、TTFT 远大于尾段解码）防飙高', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiResponses,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      // 10s 加密思考静默期，之后 300ms 吐出简短答案
      clock.advance(10000);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'Final '));
      clock.advance(300);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'answer.'));
      const usage = TokenUsage(
        promptTokens: 500,
        outputTokens: 1210,
        reasoningTokens: 1200,
        totalTokens: 1710,
      );
      tracker.onChunk(const UsageChunk(usage: usage));

      final timing = tracker.finish(finalUsage: usage, responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.durationBasis, GenerationDurationBasis.total);
      expect(timing.effectiveDurationMs, 10300);
      // 约 117.5 tok/s，而非错误的 1210 / 0.3 = 4033 tok/s
      expect(timing.tokensPerSecond, closeTo(1210 * 1000 / 10300, 0.1));
    });

    test('OpenAI Responses 带公开思考摘要流时保持纯解码口径', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiResponses,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      clock.advance(700);
      tracker.onChunk(
        const ReasoningDelta(partId: 'reasoning_0', text: 'Analyzing plan...'),
      );
      clock.advance(3300);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'Result ready.'));
      clock.advance(700);
      const usage = TokenUsage(outputTokens: 400, reasoningTokens: 320);

      final timing = tracker.finish(finalUsage: usage, responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.durationBasis, GenerationDurationBasis.decode);
      expect(timing.firstTokenLatencyMs, 700);
      expect(timing.effectiveDurationMs, 4000);
      expect(timing.tokensPerSecond, closeTo(100.0, 0.01));
    });

    test('Anthropic Messages：忽略 message_start 占位 output_tokens=1 与空签名块', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.anthropicMessages,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      // t = 120ms 收到 message_start 的占位 usage（output_tokens: 1）
      clock.advance(120);
      tracker.onChunk(
        const UsageChunk(
          usage: TokenUsage(
            uncachedInputTokens: 50,
            cacheReadTokens: 100,
            cacheWriteTokens: 0,
            promptTokens: 150,
            outputTokens: 1,
          ),
        ),
      );
      // 不应误判首字已到达
      expect(tracker.hasFirstOutput, isFalse);
      expect(tracker.liveSnapshot(), isNull);

      // t = 600ms 首个真实文本到达
      clock.advance(480);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'Claude reply '));
      expect(tracker.hasFirstOutput, isTrue);

      clock.advance(1000);
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: 'continues smoothly here.'),
      );
      final live = tracker.liveSnapshot();
      expect(live, isNotNull);
      // 流式期绝不取 message_start 的 1，而走本地分词
      expect(live!.tokenSource, OutputTokenSource.estimated);
      expect(live.outputTokens, greaterThan(1));

      // t = 2600ms 收到 message_delta 最终用量
      clock.advance(1000);
      const finalUsage = TokenUsage(promptTokens: 150, outputTokens: 200);
      tracker.onChunk(const UsageChunk(usage: finalUsage));
      final timing = tracker.finish(
        finalUsage: finalUsage,
        responseComplete: true,
      );
      expect(timing, isNotNull);
      expect(timing!.firstTokenLatencyMs, 600);
      expect(timing.effectiveDurationMs, 2000);
      expect(timing.outputTokens, 200);
      expect(timing.tokenSource, OutputTokenSource.reported);
      expect(timing.tokensPerSecond, closeTo(100.0, 0.01));
    });

    test('Anthropic Messages 未到 message_delta 即手动停止时忽略占位 1、使用本地估算', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.anthropicMessages,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      clock.advance(100);
      tracker.onChunk(const UsageChunk(usage: TokenUsage(outputTokens: 1)));
      clock.advance(400);
      tracker.onChunk(
        const TextDelta(
          partId: 'text_0',
          text: 'partial text generated before user clicked stop ',
        ),
      );
      clock.advance(1000);
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: 'more tokens streamed out'),
      );

      final timing = tracker.finish(
        finalUsage: const TokenUsage(outputTokens: 1),
        responseComplete: false,
      );
      expect(timing, isNotNull);
      expect(timing!.tokenSource, OutputTokenSource.estimated);
      expect(timing.outputTokens, greaterThan(10));
      expect(timing.effectiveDurationMs, 1000);
    });

    test('Anthropic redacted_thinking 的 PartStart 立即触发首字计时', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.anthropicMessages,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      clock.advance(500);
      tracker.onChunk(
        const PartStart(partId: 'reasoning_0', kind: PartKind.reasoning),
      );
      expect(tracker.hasFirstOutput, isTrue);

      clock.advance(3500);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'Short answer.'));
      clock.advance(500);
      const usage = TokenUsage(outputTokens: 320);
      tracker.onChunk(const UsageChunk(usage: usage));

      final timing = tracker.finish(finalUsage: usage, responseComplete: true);
      expect(timing, isNotNull);
      expect(timing!.firstTokenLatencyMs, 500);
      expect(timing.decodeDurationMs, 4000);
      expect(timing.durationBasis, GenerationDurationBasis.decode);
      expect(timing.tokensPerSecond, closeTo(80.0, 0.01));
    });

    test('Google Gemini 思考期利用 thoughtsTokenCount 实时回报速度并正确收口', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.googleGenerativeAi,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();

      // t = 500ms 思考首帧：仅上报 thoughtsTokenCount（outputTokens 为 null）
      clock.advance(500);
      tracker.onChunk(
        const UsageChunk(
          usage: TokenUsage(promptTokens: 100, reasoningTokens: 40),
        ),
      );
      tracker.onChunk(const ReasoningDelta(partId: 'reasoning_0', text: 'hmm'));
      expect(tracker.hasFirstOutput, isTrue);

      clock.advance(500);
      tracker.onChunk(
        const UsageChunk(
          usage: TokenUsage(promptTokens: 100, reasoningTokens: 90),
        ),
      );
      final live = tracker.liveSnapshot();
      expect(live, isNotNull);
      expect(live!.tokenSource, OutputTokenSource.reported);
      expect(live.outputTokens, 90);
      expect(live.tokensPerSecond, closeTo(180.0, 0.1));

      // t = 2500ms 正文完成，总输出 = candidates + thoughts = 240
      clock.advance(1500);
      const finalUsage = TokenUsage(
        promptTokens: 100,
        outputTokens: 240,
        reasoningTokens: 140,
        totalTokens: 340,
      );
      tracker.onChunk(const UsageChunk(usage: finalUsage));
      tracker.onChunk(
        const TextDelta(partId: 'text_0', text: 'Final Gemini response text.'),
      );

      final timing = tracker.finish(
        finalUsage: finalUsage,
        responseComplete: true,
      );
      expect(timing, isNotNull);
      expect(timing!.firstTokenLatencyMs, 500);
      expect(timing.effectiveDurationMs, 2000);
      expect(timing.outputTokens, 240);
      expect(timing.reasoningTokens, 140);
      expect(timing.tokenSource, OutputTokenSource.reported);
      expect(timing.tokensPerSecond, closeTo(120.0, 0.01));
    });

    test('极短无意义响应（总耗时 < 50ms 或零输出）返回 null', () {
      final clock = _FakeClock();
      final tracker = GenerationSpeedTracker(
        protocol: ApiProtocol.openaiCompletions,
        nowMs: clock.call,
        countTokens: _fixedTokenCounter,
      )..start();
      clock.advance(20);
      tracker.onChunk(const TextDelta(partId: 'text_0', text: 'hi'));
      clock.advance(10);
      expect(tracker.finish(responseComplete: true), isNull);
    });
  });

  group('ModelRequestTiming 序列化与多步加权聚合', () {
    test('JSON 往返与非法数据容错', () {
      const timing = ModelRequestTiming(
        firstTokenLatencyMs: 620,
        decodeDurationMs: 2500,
        totalDurationMs: 3120,
        effectiveDurationMs: 2500,
        durationBasis: GenerationDurationBasis.decode,
        outputTokens: 150,
        reasoningTokens: 50,
        localOutputTokens: 148,
        tokenSource: OutputTokenSource.reported,
      );
      expect(ModelRequestTiming.tryFromJson(timing.toJson()), timing);
      expect(ModelRequestTiming.tryFromJson(const {'bad': true}), isNull);
      expect(ModelRequestTiming.tryFromJson('not-a-map'), isNull);
    });

    test(
      'latestGenerationSpeedFromRequests 仅取主对话请求并按 Σoutput/Σduration 加权平均',
      () {
        final base = DateTime(2026, 12, 18, 22, 0);
        ModelRequestRecord req({
          required String id,
          required ModelRequestPurpose purpose,
          required int offsetSec,
          String? runId,
          int? outputTokens,
          int? durationMs,
        }) => ModelRequestRecord(
          id: id,
          conversationId: 'c1',
          runId: runId,
          purpose: purpose,
          status: ModelRequestStatus.completed,
          profileId: 'p1',
          protocol: ApiProtocol.openaiCompletions.name,
          requestedModelId: 'gpt-5',
          createdAt: base.add(Duration(seconds: offsetSec)),
          startedAt: base.add(Duration(seconds: offsetSec)),
          finishedAt: base.add(Duration(seconds: offsetSec + 2)),
          timing: outputTokens == null
              ? null
              : ModelRequestTiming(
                  firstTokenLatencyMs: 400,
                  decodeDurationMs: durationMs,
                  totalDurationMs: (durationMs ?? 0) + 400,
                  effectiveDurationMs: durationMs!,
                  durationBasis: GenerationDurationBasis.decode,
                  outputTokens: outputTokens,
                  localOutputTokens: outputTokens,
                  tokenSource: OutputTokenSource.reported,
                ),
        );

        final snapshot = latestGenerationSpeedFromRequests([
          // 标题与子代理请求即使更新也必须被忽略
          req(
            id: 'r-title',
            purpose: ModelRequestPurpose.conversationTitle,
            offsetSec: 30,
            runId: 'run-1',
            outputTokens: 500,
            durationMs: 1000,
          ),
          req(
            id: 'r-sub',
            purpose: ModelRequestPurpose.subagent,
            offsetSec: 25,
            runId: 'run-sub',
            outputTokens: 400,
            durationMs: 1000,
          ),
          // 主运行 step 1: 100 tok / 2s = 50 tok/s
          req(
            id: 'r-1',
            purpose: ModelRequestPurpose.chat,
            offsetSec: 0,
            runId: 'run-1',
            outputTokens: 100,
            durationMs: 2000,
          ),
          // 主运行 step 2: 300 tok / 2s = 150 tok/s
          req(
            id: 'r-2',
            purpose: ModelRequestPurpose.chat,
            offsetSec: 10,
            runId: 'run-1',
            outputTokens: 300,
            durationMs: 2000,
          ),
        ]);

        expect(snapshot, isNotNull);
        expect(snapshot!.requestId, 'r-2');
        expect(snapshot.tokensPerSecond, closeTo(150.0, 0.01));
        expect(snapshot.runRequestCount, 2);
        // 加权平均 = (100 + 300) / (2 + 2) = 100.0 tok/s
        expect(snapshot.runAverageTokensPerSecond, closeTo(100.0, 0.01));
        expect(snapshot.runTotalOutputTokens, 400);
        expect(snapshot.runTotalDurationMs, 4000);
      },
    );
  });
}
