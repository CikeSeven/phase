import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/media/media_input_spec.dart';
import 'package:phase/core/utils/token_estimator.dart';
import 'package:phase/data/models/api_protocol.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/chat_chunk.dart';
import 'package:phase/data/models/chat_message.dart';
import 'package:phase/data/models/chat_request.dart';
import 'package:phase/data/models/message_part.dart';
import 'package:phase/data/models/model_catalog.dart';
import 'package:phase/data/models/openai_compat.dart';
import 'package:phase/data/models/profile_model.dart';
import 'package:phase/data/models/provider_profile.dart';
import 'package:phase/data/models/reasoning_effort.dart';
import 'package:phase/features/chat/chat_model_selection.dart';
import 'package:phase/providers/anthropic_messages/anthropic_decoder.dart';
import 'package:phase/providers/attachment_encoder.dart';
import 'package:phase/providers/google_generative_ai/google_decoder.dart';
import 'package:phase/providers/openai_completions/openai_completions_provider.dart';
import 'package:phase/providers/openai_responses/responses_decoder.dart';
import 'package:phase/providers/request_plan.dart';
import 'package:phase/providers/tool_result_images.dart';

/// 构造最小合法 PCM16 单声道 WAV 字节，用于测试魔数探测、时长解析与四协议编码。
Uint8List buildTestWav({
  int sampleRate = 24000,
  int durationSeconds = 2,
  bool streamedPlaceholderSize = false,
}) {
  final sampleCount = sampleRate * durationSeconds;
  final dataLen = sampleCount * 2;
  final totalLen = 44 + dataLen;
  final bytes = Uint8List(totalLen);
  final view = ByteData.sublistView(bytes);
  bytes.setAll(0, ascii.encode('RIFF'));
  view.setUint32(
    4,
    streamedPlaceholderSize ? 0xFFFFFFFF : totalLen - 8,
    Endian.little,
  );
  bytes.setAll(8, ascii.encode('WAVE'));
  bytes.setAll(12, ascii.encode('fmt '));
  view.setUint32(16, 16, Endian.little);
  view.setUint16(20, 1, Endian.little); // PCM
  view.setUint16(22, 1, Endian.little); // mono
  view.setUint32(24, sampleRate, Endian.little);
  view.setUint32(28, sampleRate * 2, Endian.little);
  view.setUint16(32, 2, Endian.little); // blockAlign
  view.setUint16(34, 16, Endian.little); // bitsPerSample
  bytes.setAll(36, ascii.encode('data'));
  view.setUint32(
    40,
    streamedPlaceholderSize ? 0xFFFFFFFF : dataLen,
    Endian.little,
  );
  return bytes;
}

/// 构造最小 ISO BMFF (`ftypisom`) MP4 头部字节。
Uint8List buildTestMp4() {
  final bytes = Uint8List(32);
  final view = ByteData.sublistView(bytes);
  view.setUint32(0, 24, Endian.big);
  bytes.setAll(4, ascii.encode('ftyp'));
  bytes.setAll(8, ascii.encode('isom'));
  view.setUint32(12, 512, Endian.big);
  bytes.setAll(16, ascii.encode('isom'));
  bytes.setAll(20, ascii.encode('mp41'));
  return bytes;
}

void main() {
  group('media_input_spec 魔数探测、时长与 Token 估算', () {
    test('探测 WAV / MP3 / FLAC / OGG / M4A / MP4 / WebM 魔数与时长', () {
      final wav = buildTestWav(durationSeconds: 3);
      expect(detectAudioMimeType(wav, path: 'song.wav'), 'audio/wav');
      expect(probeWavDurationSeconds(wav), closeTo(3.0, 0.001));
      expect(
        estimateAudioTokens(
          byteLength: wav.length,
          durationSeconds: probeWavDurationSeconds(wav),
        ),
        30,
      );

      final streamedWav = buildTestWav(
        durationSeconds: 4,
        streamedPlaceholderSize: true,
      );
      expect(probeWavDurationSeconds(streamedWav), closeTo(4.0, 0.001));

      final mp3 = Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0x00, 0x00]);
      expect(detectAudioMimeType(mp3, path: 'music.mp3'), 'audio/mpeg');
      expect(openAiChatAudioFormat('audio/mpeg'), 'mp3');

      final mp4 = buildTestMp4();
      expect(detectAudioMimeType(mp4, path: 'clip.mp4'), isNull);
      expect(detectVideoMimeType(mp4, path: 'clip.mp4'), 'video/mp4');
      expect(detectAudioMimeType(mp4, path: 'voice.m4a'), 'audio/mp4');
      expect(detectVideoMimeType(mp4, path: 'voice.m4a'), isNull);
    });

    test('支持 data URL 与裸 base64 的媒体解析（对齐 Codex McpMedia）', () {
      final fromDataUrl = parseInlineMediaData(
        'data:audio/x-wav;base64,UklGRg==',
      );
      expect(fromDataUrl?.mimeType, 'audio/x-wav');
      expect(canonicalAudioMime(fromDataUrl?.mimeType), 'audio/wav');
      expect(fromDataUrl?.base64Data, 'UklGRg==');

      final raw = parseInlineMediaData('AQID', fallbackMimeType: 'audio/mp3');
      expect(canonicalAudioMime(raw?.mimeType), 'audio/mpeg');
      expect(raw?.base64Data, 'AQID');
    });
  });

  group('四协议原生音频 / 视频载荷编码与降级', () {
    late Directory temp;
    late Attachment userAudio;
    late Attachment userVideo;
    late Attachment toolAudio;
    late Attachment toolVideo;
    late Attachment emptyAudio;
    late String wavBase64;
    late String mp4Base64;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('phase-native-media-');
      final wavBytes = buildTestWav(durationSeconds: 1);
      final mp4Bytes = buildTestMp4();
      wavBase64 = base64Encode(wavBytes);
      mp4Base64 = base64Encode(mp4Bytes);

      final wavFile = await File('${temp.path}/song.wav')
          .writeAsBytes(wavBytes);
      final mp4File = await File('${temp.path}/clip.mp4')
          .writeAsBytes(mp4Bytes);
      final emptyFile = await File('${temp.path}/empty.wav').writeAsBytes([]);

      userAudio = Attachment(
        id: 'att-audio-user',
        kind: AttachmentKind.audio,
        name: 'song.wav',
        mimeType: 'audio/wav',
        size: wavBytes.length,
        localPath: wavFile.path,
        sha256: 'sha-audio-1',
        createdAt: DateTime(2026),
      );
      userVideo = Attachment(
        id: 'att-video-user',
        kind: AttachmentKind.video,
        name: 'clip.mp4',
        mimeType: 'video/mp4',
        size: mp4Bytes.length,
        localPath: mp4File.path,
        sha256: 'sha-video-1',
        createdAt: DateTime(2026),
      );
      toolAudio = Attachment(
        id: 'att-audio-tool',
        kind: AttachmentKind.artifact,
        name: 'read-song.wav',
        mimeType: 'audio/wav',
        size: wavBytes.length,
        localPath: wavFile.path,
        createdAt: DateTime(2026),
      );
      toolVideo = Attachment(
        id: 'att-video-tool',
        kind: AttachmentKind.artifact,
        name: 'read-clip.mp4',
        mimeType: 'video/mp4',
        size: mp4Bytes.length,
        localPath: mp4File.path,
        createdAt: DateTime(2026),
      );
      emptyAudio = Attachment(
        id: 'att-audio-empty',
        kind: AttachmentKind.artifact,
        name: 'empty.wav',
        mimeType: 'audio/wav',
        size: 0,
        localPath: emptyFile.path,
        createdAt: DateTime(2026),
      );
    });

    tearDown(() async => temp.delete(recursive: true));

    ChatRequest buildRequest({String modelId = 'gemini-3-pro-preview'}) =>
        ChatRequest(
          modelId: modelId,
          messages: [
            ResolvedMessage(
              role: ChatRole.user,
              parts: [
                const ResolvedText('听一下这段音乐并看看视频'),
                ResolvedAudio(userAudio),
                ResolvedVideo(userVideo),
              ],
            ),
            const ResolvedMessage(
              role: ChatRole.assistant,
              parts: [
                ResolvedToolCall(
                  callId: 'call-read',
                  toolName: 'read_file',
                  arguments: {'path': 'song.wav'},
                ),
              ],
            ),
            ResolvedMessage(
              role: ChatRole.tool,
              parts: [
                ResolvedToolResult(
                  callId: 'call-read',
                  content: '{"type":"audio","name":"read-song.wav"}',
                  audios: [toolAudio],
                  videos: [toolVideo],
                ),
              ],
            ),
          ],
        );

    test('OpenAI Responses 下发 input_audio 与 client-side input_video_reference + video_read 工具', () async {
      final payload = await buildResponsesPayload(
        buildRequest(modelId: 'gpt-6.3-astra'),
        supportsAudio: true,
        supportsVideo: true,
      );
      final tools = payload['tools'] as List;
      expect(
        tools,
        contains(equals({'type': 'video_read', 'execution': 'client'})),
      );

      final input = payload['input'] as List;
      final userContent = (input.first as Map)['content'] as List;
      expect(
        userContent,
        contains(
          equals({
            'type': 'input_audio',
            'audio_url': 'data:audio/wav;base64,$wavBase64',
          }),
        ),
      );
      expect(
        userContent,
        contains(
          equals({
            'type': 'input_video_reference',
            'execution': 'client',
            'video_id': userVideo.id,
          }),
        ),
      );
      // 保留本地路径元数据标签。
      expect(
        userContent.whereType<Map>().any(
          (p) =>
              p['type'] == 'input_text' &&
              (p['text'] as String).contains('<attached_audio '),
        ),
        isTrue,
      );
      expect(
        userContent.whereType<Map>().any(
          (p) =>
              p['type'] == 'input_text' &&
              (p['text'] as String).contains('<attached_video '),
        ),
        isTrue,
      );

      // 工具结果音频归属 function_call_output，工具视频紧随其后作为 user 消息挂载 input_video_reference。
      final toolOutputItem = input[input.length - 2] as Map;
      expect(toolOutputItem['type'], 'function_call_output');
      final toolOutput = toolOutputItem['output'] as List;
      expect(
        toolOutput,
        contains(
          equals({
            'type': 'input_audio',
            'audio_url': 'data:audio/wav;base64,$wavBase64',
          }),
        ),
      );
      final trailingUser = input.last as Map;
      expect(trailingUser['role'], 'user');
      expect(
        trailingUser['content'] as List,
        contains(
          equals({
            'type': 'input_video_reference',
            'execution': 'client',
            'video_id': toolVideo.id,
          }),
        ),
      );
    });

    test('OpenAI Responses 正确解码并回放 video_metadata_call 与 video_read_call 闭环，且 FLAC 自动转 WAV', () async {
      // 1. 验证 SSE 解码（含 output_item.done + response.completed 幂等去重）
      final sseLines = [
        jsonEncode({
          'type': 'response.output_item.done',
          'output_index': 0,
          'item': {
            'id': 'vm_1',
            'type': 'video_metadata_call',
            'call_id': 'call_meta_1',
            'execution': 'client',
            'video_id': 'att-video-user',
          },
        }),
        jsonEncode({
          'type': 'response.output_item.done',
          'output_index': 1,
          'item': {
            'id': 'vr_1',
            'type': 'video_read_call',
            'call_id': 'call_read_1',
            'status': 'completed',
            'video_id': 'att-video-user',
            'start_seconds': 0.0,
            'end_seconds': 2.0,
            'modalities': ['frames', 'audio'],
            'frames': {'fps': 1.0},
          },
        }),
        jsonEncode({
          'type': 'response.completed',
          'response': {
            'id': 'resp_1',
            'status': 'completed',
            'output': [
              {
                'id': 'vm_1',
                'type': 'video_metadata_call',
                'call_id': 'call_meta_1',
                'execution': 'client',
                'video_id': 'att-video-user',
              },
              {
                'id': 'vr_1',
                'type': 'video_read_call',
                'call_id': 'call_read_1',
                'status': 'completed',
                'video_id': 'att-video-user',
                'start_seconds': 0.0,
                'end_seconds': 2.0,
                'modalities': ['frames', 'audio'],
                'frames': {'fps': 1.0},
              },
            ],
          },
        }),
      ];
      final sseBytes = utf8.encode(
        sseLines.map((line) => 'data: $line\n\n').join(),
      );
      final chunks = await ResponsesSseDecoder.decode(Stream.value(sseBytes))
          .toList();
      final deltas = chunks
          .whereType<ToolCallDelta>()
          .where((d) => d.argumentsFragment != null)
          .toList();
      // 幂等去重：response.completed 重复携带同一 item 时不二次追加参数片段。
      expect(deltas, hasLength(2));
      expect(deltas[0].toolName, 'video_metadata');
      expect(deltas[0].callId, 'call_meta_1');
      expect(deltas[1].toolName, 'video_read');
      expect(deltas[1].callId, 'call_read_1');
      final readArgs =
          jsonDecode(deltas[1].argumentsFragment!) as Map<String, dynamic>;
      expect(readArgs['start_seconds'], 0.0);

      final ends = chunks
          .whereType<PartEnd>()
          .map((e) => e.part)
          .whereType<ToolCallPart>()
          .toList();
      expect(ends, hasLength(2));
      expect(ends[0].toolCallId, 'call_meta_1');
      expect(
        (ends[0].providerData?['item'] as Map)['type'],
        'video_metadata_call',
      );
      expect(ends[1].toolCallId, 'call_read_1');
      expect((ends[1].providerData?['item'] as Map)['execution'], 'client');

      // 2. 验证回放 video_metadata_call_output 与 video_read_call_output 及 RequestPlan 投影
      final frameFile = await File('${temp.path}/frame0.jpg')
          .writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
      final frameAtt = Attachment(
        id: 'att-frame-0',
        kind: AttachmentKind.artifact,
        name: 'frame0.jpg',
        mimeType: 'image/jpeg',
        size: 4,
        localPath: frameFile.path,
        createdAt: DateTime(2026),
      );
      final replayRequest = ChatRequest(
        modelId: 'gpt-6.3-astra',
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [const ResolvedText('看视频'), ResolvedVideo(userVideo)],
          ),
          ResolvedMessage(
            role: ChatRole.assistant,
            parts: [
              ResolvedToolCall(
                callId: 'call_meta_1',
                toolName: 'video_metadata',
                arguments: const {'video_id': 'att-video-user'},
                providerData: ends[0].providerData,
              ),
              ResolvedToolCall(
                callId: 'call_read_1',
                toolName: 'video_read',
                arguments: readArgs,
                providerData: ends[1].providerData,
              ),
            ],
          ),
          ResolvedMessage(
            role: ChatRole.tool,
            parts: [
              ResolvedToolResult(
                callId: 'call_meta_1',
                content: jsonEncode({
                  'type': 'video_metadata_result',
                  'duration_seconds': 2.0,
                  'width': 320,
                  'height': 240,
                  'source_fps': 10.0,
                  'has_audio': true,
                }),
              ),
              ResolvedToolResult(
                callId: 'call_read_1',
                content: jsonEncode({
                  'type': 'video_read_result',
                  'frames': [
                    {'timestamp_seconds': 0.5, 'artifactId': frameAtt.id},
                  ],
                  'audio': {'start_seconds': 0.0, 'artifactId': toolAudio.id},
                }),
                images: [frameAtt],
                audios: [toolAudio],
              ),
            ],
          ),
        ],
      );
      final replayPayload = await buildResponsesPayload(
        replayRequest,
        supportsAudio: true,
        supportsVideo: true,
      );
      final items = replayPayload['input'] as List;
      expect(
        items.whereType<Map>().any(
          (i) =>
              i['type'] == 'video_metadata_call_output' &&
              i['call_id'] == 'call_meta_1' &&
              (i['output'] as Map)['width'] == 320,
        ),
        isTrue,
      );
      final readOutputItem = items.whereType<Map>().firstWhere(
        (i) =>
            i['type'] == 'video_read_call_output' &&
            i['call_id'] == 'call_read_1',
      );
      expect(readOutputItem['status'], 'completed');
      expect(readOutputItem['execution'], 'client');
      final readOutput = readOutputItem['output'] as Map;
      expect((readOutput['frames'] as List).single['timestamp_seconds'], 0.5);
      expect(
        ((readOutput['frames'] as List).single['image_url'] as String)
            .startsWith('data:image/jpeg;base64,'),
        isTrue,
      );
      expect(
        ((readOutput['audio'] as Map)['audio_url'] as String).startsWith(
          'data:audio/wav;base64,',
        ),
        isTrue,
      );

      // 3. FLAC 音频自动转码为 24 kHz 单声道 WAV 内联发送，不发非法 audio/flac
      final flacPath = '${temp.path}/tone.flac';
      final flacGen = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=1',
        '-c:a',
        'flac',
        flacPath,
      ]);
      expect(flacGen.exitCode, 0);
      final flacAtt = Attachment(
        id: 'att-audio-flac',
        kind: AttachmentKind.audio,
        name: 'tone.flac',
        mimeType: 'audio/flac',
        size: await File(flacPath).length(),
        localPath: flacPath,
        createdAt: DateTime(2026),
      );
      final flacPayload = await buildResponsesPayload(
        ChatRequest(
          modelId: 'gpt-6.3-astra',
          messages: [
            ResolvedMessage(
              role: ChatRole.user,
              parts: [const ResolvedText('听这段无损音频'), ResolvedAudio(flacAtt)],
            ),
          ],
        ),
        supportsAudio: true,
      );
      final flacContent =
          ((flacPayload['input'] as List).first as Map)['content'] as List;
      expect(
        flacContent.whereType<Map>().any(
          (b) =>
              b['type'] == 'input_audio' &&
              (b['audio_url'] as String).startsWith('data:audio/wav;base64,'),
        ),
        isTrue,
      );
    });

    test(
      'OpenAI Chat Completions 下发 input_audio 与 video_url 并展开工具媒体观察',
      () async {
        final payload = await buildCompletionsPayload(
          buildRequest(modelId: 'qwen-omni'),
          compat: const OpenAiCompat(),
          supportsAudio: true,
          supportsVideo: true,
        );
        final messages = payload['messages'] as List;
        final userContent = (messages.first as Map)['content'] as List;
        expect(
          userContent,
          contains(
            equals({
              'type': 'input_audio',
              'input_audio': {'data': wavBase64, 'format': 'wav'},
            }),
          ),
        );
        expect(
          userContent,
          contains(
            equals({
              'type': 'video_url',
              'video_url': {'url': 'data:video/mp4;base64,$mp4Base64'},
            }),
          ),
        );

        // 工具结果音频与视频在 Chat Completions 中展开为紧跟其后的 user 观察消息。
        final observation = messages.last as Map;
        expect(observation['role'], 'user');
        final obsContent = observation['content'] as List;
        expect(
          obsContent,
          contains(
            equals({
              'type': 'input_audio',
              'input_audio': {'data': wavBase64, 'format': 'wav'},
            }),
          ),
        );
        expect(
          obsContent,
          contains(
            equals({
              'type': 'video_url',
              'video_url': {'url': 'data:video/mp4;base64,$mp4Base64'},
            }),
          ),
        );
      },
    );

    test(
      'OpenAI Chat Completions 正确编码 OGG 音频，遇到不支持的音频格式时保留路径标签并明确提示',
      () async {
        final oggBytes = Uint8List.fromList([
          ...ascii.encode('OggS'),
          0x00,
          0x02,
          0x00,
          0x00,
        ]);
        final oggFile = await File('${temp.path}/voice.ogg')
            .writeAsBytes(oggBytes);
        final oggAttachment = Attachment(
          id: 'att-audio-ogg',
          kind: AttachmentKind.audio,
          name: 'voice.ogg',
          mimeType: 'audio/ogg',
          size: oggBytes.length,
          localPath: oggFile.path,
          createdAt: DateTime(2026),
        );
        final amrFile = await File('${temp.path}/legacy.amr')
            .writeAsBytes(const [0x23, 0x21, 0x41, 0x4D, 0x52, 0x0A]);
        final amrAttachment = Attachment(
          id: 'att-audio-amr',
          kind: AttachmentKind.audio,
          name: 'legacy.amr',
          mimeType: 'audio/amr',
          size: 6,
          localPath: amrFile.path,
          createdAt: DateTime(2026),
        );
        final payload = await buildCompletionsPayload(
          ChatRequest(
            modelId: 'gpt-4o-audio-preview',
            messages: [
              ResolvedMessage(
                role: ChatRole.user,
                parts: [
                  const ResolvedText('听一下这两段语音'),
                  ResolvedAudio(oggAttachment),
                  ResolvedAudio(amrAttachment),
                ],
              ),
            ],
          ),
          compat: const OpenAiCompat(),
          supportsAudio: true,
        );
        final messages = payload['messages'] as List;
        final parts = (messages.first as Map)['content'] as List;
        expect(
          parts,
          contains(
            equals({
              'type': 'input_audio',
              'input_audio': {'data': base64Encode(oggBytes), 'format': 'ogg'},
            }),
          ),
        );
        final joinedText = parts
            .whereType<Map>()
            .where((item) => item['type'] == 'text')
            .map((item) => item['text']?.toString() ?? '')
            .join('\n');
        expect(joinedText, contains('legacy.amr'));
        expect(joinedText, contains('不支持的音频格式'));
      },
    );

    test(
      '未登记模型在 describeChatModelSelection 与 planRequest 中按目录自动回退多模态能力',
      () async {
        const catalog = ModelCatalog(
          providers: {
            'google': {
              'gemini-2.5-pro': ModelCatalogEntry(
                inputModalities: ModelInputModalities(
                  image: true,
                  audio: true,
                  video: true,
                ),
              ),
            },
            'deepseek': {
              'deepseek-v4-pro': ModelCatalogEntry(
                inputModalities: ModelInputModalities(
                  image: false,
                  audio: false,
                  video: false,
                ),
              ),
            },
          },
        );
        final googleProfile = ProviderProfile(
          id: 'p-google',
          name: 'Google',
          protocol: ApiProtocol.googleGenerativeAi,
          baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
          presetId: 'google',
          models: const [],
          createdAt: DateTime(2026),
        );
        final deepseekProfile = ProviderProfile(
          id: 'p-ds',
          name: 'DeepSeek',
          protocol: ApiProtocol.openaiCompletions,
          baseUrl: 'https://api.deepseek.com/v1',
          presetId: 'deepseek',
          models: const [],
          createdAt: DateTime(2026),
        );

        expect(
          modelSupportsAudio(googleProfile, 'gemini-2.5-pro', catalog: catalog),
          isTrue,
        );
        expect(
          modelSupportsVideo(googleProfile, 'gemini-2.5-pro', catalog: catalog),
          isTrue,
        );
        expect(
          modelSupportsImages(
            deepseekProfile,
            'deepseek-v4-pro',
            catalog: catalog,
          ),
          isFalse,
        );

        final selected = describeChatModelSelection(
          profile: googleProfile,
          model: 'gemini-2.5-pro',
          effort: ReasoningEffort.off,
          catalog: catalog,
        );
        expect(selected.supportsImages, isTrue);
        expect(selected.supportsAudio, isTrue);
        expect(selected.supportsVideo, isTrue);

        final plan = await planRequest(
          googleProfile,
          ChatRequest(
            modelId: 'gemini-2.5-pro',
            messages: [
              ResolvedMessage(
                role: ChatRole.user,
                parts: [const ResolvedText('看视频'), ResolvedVideo(userVideo)],
              ),
            ],
          ),
          catalog: catalog,
        );
        expect(plan.configurationSnapshot['supportsVideo'], isTrue);
        final contents = plan.payload['contents'] as List;
        final parts = (contents.first as Map)['parts'] as List;
        expect(
          parts,
          contains(
            equals({
              'inline_data': {'mime_type': 'video/mp4', 'data': mp4Base64},
            }),
          ),
        );
      },
    );

    test('Google Gemini 3+ 在用户消息与 functionResponse.parts 均原生携带音频和视频', () async {
      final payload = await buildGooglePayload(
        buildRequest(modelId: 'gemini-3-pro-preview'),
        supportsAudio: true,
        supportsVideo: true,
      );
      final contents = payload['contents'] as List;
      final userParts = (contents.first as Map)['parts'] as List;
      expect(
        userParts,
        contains(
          equals({
            'inline_data': {'mime_type': 'audio/wav', 'data': wavBase64},
          }),
        ),
      );
      expect(
        userParts,
        contains(
          equals({
            'inline_data': {'mime_type': 'video/mp4', 'data': mp4Base64},
          }),
        ),
      );

      final toolParts = (contents.last as Map)['parts'] as List;
      final fnResp = (toolParts.first as Map)['functionResponse'] as Map;
      expect(fnResp['parts'], [
        {
          'inlineData': {'mimeType': 'audio/wav', 'data': wavBase64},
        },
        {
          'inlineData': {'mimeType': 'video/mp4', 'data': mp4Base64},
        },
      ]);
    });

    test('Google Gemini 2.x 将工具音频/视频展开到后续 user inline_data', () async {
      final payload = await buildGooglePayload(
        buildRequest(modelId: 'gemini-2.5-pro'),
        supportsAudio: true,
        supportsVideo: true,
      );
      final contents = payload['contents'] as List;
      final trailingUser = contents.last as Map;
      expect(trailingUser['role'], 'user');
      final parts = trailingUser['parts'] as List;
      expect(
        parts,
        contains(
          equals({
            'inline_data': {'mime_type': 'audio/wav', 'data': wavBase64},
          }),
        ),
      );
      expect(
        parts,
        contains(
          equals({
            'inline_data': {'mime_type': 'video/mp4', 'data': mp4Base64},
          }),
        ),
      );
    });

    test('Anthropic Messages 与未开启音视频能力时均优雅降级为文本占位，不发送非法块', () async {
      final anthropic = await buildAnthropicPayload(
        buildRequest(modelId: 'claude-sonnet-4'),
        supportsAudio: true,
        supportsVideo: true,
      );
      final messages = anthropic['messages'] as List;
      for (final msg in messages) {
        final content = (msg as Map)['content'] as List;
        for (final block in content.whereType<Map>()) {
          expect(block['type'], isNot('input_audio'));
          expect(block['type'], isNot('video_url'));
        }
      }

      // 模型关闭 supportsAudio / supportsVideo 时，Google 同样降级回路径标签与省略文案。
      final disabledGoogle = await buildGooglePayload(
        buildRequest(modelId: 'gemini-3-pro-preview'),
        supportsAudio: false,
        supportsVideo: false,
      );
      final userParts =
          ((disabledGoogle['contents'] as List).first as Map)['parts'] as List;
      expect(
        userParts.whereType<Map>().any((p) => p.containsKey('inline_data')),
        isFalse,
      );
      expect(
        userParts.whereType<Map>().any(
          (p) => (p['text'] as String?)?.contains('<attached_audio ') == true,
        ),
        isTrue,
      );
      expect(
        userParts.whereType<Map>().any(
          (p) => (p['text'] as String?)?.contains('<attached_video ') == true,
        ),
        isTrue,
      );
    });

    test('空音频与缺失文件降级为显式提示，不阻断请求构建', () async {
      final req = ChatRequest(
        modelId: 'gpt-6.3-astra',
        messages: [
          ResolvedMessage(
            role: ChatRole.user,
            parts: [ResolvedAudio(emptyAudio)],
          ),
        ],
      );
      final payload = await buildResponsesPayload(req, supportsAudio: true);
      final userContent =
          ((payload['input'] as List).first as Map)['content'] as List;
      expect(userContent, [
        {'type': 'input_text', 'text': '[音频已省略：音频内容为空]'},
      ]);
    });

    test('RequestPlan 为音频/视频建立媒体指纹且不把 base64 计为正文 Token', () async {
      final profile = ProviderProfile(
        id: 'p-google',
        name: 'Google',
        protocol: ApiProtocol.googleGenerativeAi,
        baseUrl: 'https://generativelanguage.googleapis.com',
        models: const [
          ProfileModel(
            id: 'gemini-3-pro-preview',
            supportsAudio: true,
            supportsVideo: true,
          ),
        ],
        createdAt: DateTime(2026),
      );
      final plan = await planRequest(profile, buildRequest());
      expect(plan.imageTokens, greaterThan(0));
      // 1 秒 WAV + 32B MP4 base64 超过 64KB，但被媒体指纹折算后 messageTokens 不含巨量 base64 字节。
      expect(plan.messageTokens, lessThan(2000));
      expect(plan.configurationSnapshot['supportsAudio'], isTrue);
      expect(plan.configurationSnapshot['supportsVideo'], isTrue);
    });
  });

  group('projectToolResultMedia 历史媒体合并预算裁剪', () {
    Attachment fakeAudio(String id, int size) => Attachment(
      id: id,
      kind: AttachmentKind.artifact,
      name: '$id.mp3',
      mimeType: 'audio/mpeg',
      size: size,
      localPath: '/tmp/$id.mp3',
      createdAt: DateTime(2026),
    );

    test('超限时从最旧工具结果淘汰并保留最新一笔，且幂等可逆重算', () {
      final a1 = fakeAudio('a1', 20 * 1024 * 1024);
      final a2 = fakeAudio('a2', 18 * 1024 * 1024);
      final messages = [
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'c1',
              recordId: 'r1',
              content: 'audio 1',
              audios: [a1],
            ),
          ],
        ),
        ResolvedMessage(
          role: ChatRole.tool,
          parts: [
            ResolvedToolResult(
              callId: 'c2',
              recordId: 'r2',
              content: 'audio 2',
              audios: [a2],
            ),
          ],
        ),
      ];
      expect(hasReducibleToolMedia(messages), isTrue);

      final projected = projectToolResultMedia(messages);
      final first = projected[0].parts.single as ResolvedToolResult;
      final second = projected[1].parts.single as ResolvedToolResult;
      expect(first.audios, isEmpty);
      expect(first.omittedAudios, [a1]);
      expect(
        toolResultTextWithOmittedImages(first),
        contains('[历史音频已省略：a1.mp3'),
      );
      expect(second.audios, [a2]);
      expect(second.omittedAudios, isEmpty);
      expect(hasReducibleToolMedia(projected), isFalse);

      // 幂等校验：对仅含首条前缀重算时应还原 a1。
      final prefixRestored = projectToolResultMedia([projected[0]]);
      final restoredFirst =
          prefixRestored.single.parts.single as ResolvedToolResult;
      expect(restoredFirst.audios, [a1]);
      expect(restoredFirst.omittedAudios, isEmpty);
    });
  });

  group('图片分块 Token 估算与超长文本线性校准', () {
    Uint8List buildPngHeader(int width, int height) {
      final bytes = Uint8List(33);
      bytes.setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final view = ByteData.sublistView(bytes);
      view.setUint32(8, 13, Endian.big);
      bytes.setAll(12, ascii.encode('IHDR'));
      view.setUint32(16, width, Endian.big);
      view.setUint32(20, height, Endian.big);
      return bytes;
    }

    test(
      'probeImageDimensions 解析 PNG/GIF 宽高，estimateImageTokens 按 512px 瓦片估算',
      () {
        final smallPng = buildPngHeader(480, 260);
        expect(probeImageDimensions(smallPng), (width: 480, height: 260));
        expect(estimateImageTokens(width: 480, height: 260), 256);

        final hdPng = buildPngHeader(1280, 720);
        expect(probeImageDimensions(hdPng), (width: 1280, height: 720));
        expect(estimateImageTokens(width: 1280, height: 720), 1105);

        // 缺少宽高但有远程 URL（无 byteLength）回退到保守 1024 而非 4096
        expect(estimateImageTokens(), 1024);

        final gif = Uint8List.fromList([
          ...ascii.encode('GIF89a'),
          0x40, 0x01, // width=320 LE
          0xF0, 0x00, // height=240 LE
        ]);
        expect(probeImageDimensions(gif), (width: 320, height: 240));
      },
    );

    test('RequestPlan 自动探测内嵌 PNG 尺寸而非一刀切 4096', () async {
      final dir = await Directory.systemTemp.createTemp('phase_img_tok_');
      addTearDown(() => dir.delete(recursive: true));
      final pngFile = File('${dir.path}/small.png')
        ..writeAsBytesSync(buildPngHeader(480, 260));
      final attachment = Attachment(
        id: 'img-small',
        kind: AttachmentKind.image,
        name: 'small.png',
        mimeType: 'image/png',
        size: pngFile.lengthSync(),
        localPath: pngFile.path,
        width: 480,
        height: 260,
        createdAt: DateTime(2026),
      );
      final profile = ProviderProfile(
        id: 'p-openai',
        name: 'OpenAI',
        protocol: ApiProtocol.openaiCompletions,
        baseUrl: 'https://api.openai.com/v1',
        models: const [ProfileModel(id: 'gpt-4o', supportsImages: true)],
        createdAt: DateTime(2026),
      );
      final plan = await planRequest(
        profile,
        ChatRequest(
          modelId: 'gpt-4o',
          messages: [
            ResolvedMessage(
              role: ChatRole.user,
              parts: [const ResolvedText('看图'), ResolvedImage(attachment)],
            ),
          ],
        ),
      );
      expect(plan.imageTokens, 256);
    });

    test('超过 16 KiB 的密集 ASCII 日志与长中文走校准估算不严重低估或翻倍高估', () {
      final logLine =
          '2026-12-20T14:22:01.483Z [WARN] pod=gateway-7f8d9c4b-x2k9p '
          'trace_id=9f8e7d6c5b4a3210 latency_ms=482 status=503 '
          'upstream=10.24.18.92:8443 err="circuit_breaker_open" retry=3/5\n';
      final longLogs = logLine * 160; // ~27 KiB > 16384 chars
      final logEst = TokenEstimator.estimateText(longLogs);
      // 旧版 /3.7 仅估 ~7400（低估 ~27%）；校准后应在 9000..11500 区间
      expect(logEst, inInclusiveRange(9000, 11500));

      final longChinese = '这是一段用于测试多语言分词器长中文段落校准精度的真实技术文档说明内容。' * 550;
      final zhEst = TokenEstimator.estimateText(longChinese);
      // ~18150 汉字按 ~0.70 tok/char 应落在 11500..14500 区间（而非旧版 ~17500+）
      expect(zhEst, inInclusiveRange(11500, 14500));
    });
  });
}
