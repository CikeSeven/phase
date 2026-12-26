import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/theme/app_theme.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/tool_call_record.dart';
import 'package:phase/data/models/tool_policy.dart';
import 'package:phase/features/chat/tool_confirmation_sheet.dart';
import 'package:phase/features/content/media_gallery_preview_page.dart';
import 'package:phase/features/tools/media_generation_presentation.dart';
import 'package:phase/features/tools/tool_card.dart';
import 'package:phase/features/tools/tool_executor.dart';
import 'package:phase/features/tools/tool_media_generation_panel.dart';

/// 1x1 合法 PNG 图像，供组件测试真实加载。
final _validPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1f,
  0x15,
  0xc4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0a,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9c,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0d,
  0x0a,
  0x2d,
  0xb4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
]);

void main() {
  final now = DateTime(2026, 12, 26, 23, 0);

  testWidgets('生图与生视频工具卡片四态（收起/展开/待确认/失败）在素绢与墨纸主题及 320dp 窄屏无溢出', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('phase_media_card_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final img1 = File('${dir.path}/img1.png')..writeAsBytesSync(_validPng);
    final img2 = File('${dir.path}/img2.png')..writeAsBytesSync(_validPng);
    final vid = File('${dir.path}/clip.mp4')
      ..writeAsBytesSync(const [0, 0, 0, 24, 102, 116, 121, 112, 0, 0, 0, 0]);

    final imgAtt1 = Attachment(
      id: 'att-img-1',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: '生成图片-1.png',
      mimeType: 'image/png',
      size: _validPng.length,
      localPath: img1.path,
      width: 1536,
      height: 1024,
      createdAt: now,
    );
    final imgAtt2 = Attachment(
      id: 'att-img-2',
      conversationId: 'c1',
      kind: AttachmentKind.image,
      name: '生成图片-2.png',
      mimeType: 'image/png',
      size: _validPng.length,
      localPath: img2.path,
      width: 1536,
      height: 1024,
      createdAt: now,
    );
    final vidAtt = Attachment(
      id: 'att-vid-1',
      conversationId: 'c1',
      kind: AttachmentKind.video,
      name: '生成视频-1.mp4',
      mimeType: 'video/mp4',
      size: 4820000,
      localPath: vid.path,
      createdAt: now,
    );

    final multiImageRecord = ToolCallRecord(
      id: 'tc-img-multi',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_image',
      arguments: const {
        'prompt': '一幅宋代青绿山水卷轴，远山云雾缭绕',
        'aspect_ratio': '16:9',
        'quality': 'high',
        'background': 'transparent',
        'output_format': 'png',
        'count': 2,
        'reference_images': ['sketch.png'],
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.succeeded,
      result: jsonEncode({
        'kind': 'generate_image',
        'model': 'gemini-2.5-flash-image',
        'protocol': 'geminiNative',
        'mode': 'edit',
        'aspectRatio': '16:9',
        'background': 'transparent',
        'revisedPrompt': 'Song dynasty blue-green landscape scroll',
        'images': [
          {
            'attachmentId': 'att-img-1',
            'name': '生成图片-1.png',
            'width': 1536,
            'height': 1024,
            'sizeBytes': 12345,
            'mimeType': 'image/png',
          },
          {
            'attachmentId': 'att-img-2',
            'name': '生成图片-2.png',
            'width': 1536,
            'height': 1024,
            'sizeBytes': 12345,
            'mimeType': 'image/png',
          },
        ],
      }),
      artifacts: const ['att-img-1', 'att-img-2'],
      createdAt: now,
      startedAt: now,
      finishedAt: now.add(const Duration(seconds: 4)),
    );

    final videoDoneRecord = ToolCallRecord(
      id: 'tc-vid-done',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_video',
      arguments: const {
        'prompt': '航拍镜头掠过雪山云海',
        'first_frame': 'start.png',
        'last_frame': 'end.png',
        'duration': 8,
        'resolution': '1080p',
        'generate_audio': true,
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.succeeded,
      result: jsonEncode({
        'kind': 'generate_video',
        'model': 'veo-3.1',
        'protocol': 'googleVeo',
        'mode': 'first_last_frame',
        'taskId': 'op-999',
        'durationSeconds': 8.0,
        'width': 1920,
        'height': 1080,
        'hasAudio': true,
        'resolution': '1080p',
      }),
      artifacts: const ['att-vid-1'],
      createdAt: now,
      startedAt: now,
      finishedAt: now.add(const Duration(seconds: 30)),
    );

    final videoConfirmRecord = ToolCallRecord(
      id: 'tc-vid-confirm',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_video',
      arguments: const {
        'prompt': '海浪拍打黑色玄武岩海岸',
        'first_frame': 'coast.png',
        'duration': 5,
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.awaitingConfirmation,
      createdAt: now,
    );

    final videoFailRecord = ToolCallRecord(
      id: 'tc-vid-fail',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_video',
      arguments: const {'prompt': '城市夜景延时', 'duration': 8},
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.failed,
      result: jsonEncode({
        'kind': 'generate_video',
        'model': 'sora-2',
        'protocol': 'openaiSora',
        'statusCode': 400,
        'taskId': 'vid-job-42',
        'resumable': true,
        'error': '视频生成超时，请稍后重试',
      }),
      createdAt: now,
      startedAt: now,
      finishedAt: now.add(const Duration(seconds: 12)),
    );

    for (final dark in const [false, true]) {
      tester.view.physicalSize = const Size(320, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Attachment? openedVideo;
      int? openedGalleryIndex;

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('media-card-theme-$dark'),
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.25),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ToolCard(
                    record: multiImageRecord,
                    artifacts: [imgAtt1, imgAtt2],
                    onOpenGallery: (_, idx, _) => openedGalleryIndex = idx,
                  ),
                  ToolCard(
                    record: videoDoneRecord,
                    artifacts: [vidAtt],
                    onOpenArtifact: (a) => openedVideo = a,
                  ),
                  ToolCard(record: videoConfirmRecord),
                  ToolCard(record: videoFailRecord),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 收起行标题、右侧等宽摘要与多图网格 / 视频海报预览
      expect(find.text('参考图生成'), findsOneWidget);
      expect(find.text('2 张 · 1536×1024'), findsOneWidget);
      expect(find.byType(GeneratedImageShowcase), findsOneWidget);
      expect(find.text('1/2'), findsOneWidget);
      expect(find.text('2/2'), findsOneWidget);
      expect(find.text('全部保存'), findsOneWidget);

      expect(find.text('首尾帧生成视频'), findsOneWidget);
      expect(find.text('00:08 · 1920×1080'), findsNWidgets(2));
      expect(find.byType(GeneratedVideoShowcase), findsOneWidget);

      // 2) 确认态直接展示结构化预览面板（不落入原始 JSON）
      expect(find.text('待确认'), findsOneWidget);
      expect(find.text('首帧 · coast.png'), findsOneWidget);

      // 3) 展开生图与失败视频卡片，校验绝不裸露内部 JSON 键名
      await tester.ensureVisible(
        find.byKey(const ValueKey('tool-toggle-tc-img-multi')),
      );
      await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-img-multi')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('tool-toggle-tc-vid-fail')),
      );
      await tester.tap(find.byKey(const ValueKey('tool-toggle-tc-vid-fail')));
      await tester.pumpAndSettle();

      expect(find.text('HTTP 400'), findsOneWidget);
      expect(find.textContaining('vid-job-42'), findsOneWidget);
      expect(find.textContaining('attachmentId'), findsNothing);
      expect(find.textContaining('resumable'), findsNothing);
      expect(find.textContaining('statusCode'), findsNothing);

      // 4) 点击图片网格第 2 张进入画廊回调，点击视频封面触发播放回调
      await tester.tap(find.byKey(const ValueKey('tool-artifact-att-img-2')));
      await tester.pump();
      expect(openedGalleryIndex, 1);

      await tester.tap(find.byKey(const ValueKey('tool-artifact-att-vid-1')));
      await tester.pump();
      expect(openedVideo?.id, 'att-vid-1');

      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('MediaGalleryPreviewPage 支持多图切换、棋盘格切换与提示词信息抽屉', (tester) async {
    final dir = Directory.systemTemp.createTempSync('phase_gallery_page_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f1 = File('${dir.path}/a.png')..writeAsBytesSync(_validPng);
    final f2 = File('${dir.path}/b.png')..writeAsBytesSync(_validPng);
    final items = [
      Attachment(
        id: 'g1',
        kind: AttachmentKind.image,
        name: '图一.png',
        mimeType: 'image/png',
        size: _validPng.length,
        localPath: f1.path,
        width: 1024,
        height: 1024,
        createdAt: now,
      ),
      Attachment(
        id: 'g2',
        kind: AttachmentKind.image,
        name: '图二.png',
        mimeType: 'image/png',
        size: _validPng.length,
        localPath: f2.path,
        width: 1536,
        height: 1024,
        createdAt: now,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaGalleryPreviewPage(
          attachments: items,
          prompt: '明月松间照，清泉石上流',
          specPills: const ['16:9', '高画质'],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('图一.png'), findsOneWidget);
    expect(find.textContaining('1 / 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gallery-thumb-1')));
    await tester.pumpAndSettle();
    expect(find.text('图二.png'), findsOneWidget);
    expect(find.textContaining('2 / 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gallery-toggle-info')));
    await tester.pumpAndSettle();
    expect(find.text('明月松间照，清泉石上流'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gallery-toggle-checkerboard')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('ToolConfirmationSheet 复用 ToolMediaGenerationPanel 展示待确认预览', (
    tester,
  ) async {
    final confirmRecord = ToolCallRecord(
      id: 'tc-confirm-sheet',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_video',
      arguments: const {
        'prompt': '航拍镜头缓缓掠过金色麦田',
        'first_frame': 'field_start.png',
        'last_frame': 'field_end.png',
        'duration': 8,
        'resolution': '1080p',
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.awaitingConfirmation,
      createdAt: now,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ToolConfirmationSheet(
            request: ToolConfirmationRequest(
              record: confirmRecord,
              summary: '首尾帧生成视频',
              policy: ToolPolicy.ask,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ToolMediaGenerationPanel), findsOneWidget);
    expect(find.text('首帧 · field_start.png'), findsOneWidget);
    expect(find.text('尾帧 · field_end.png'), findsOneWidget);
    expect(find.text('航拍镜头缓缓掠过金色麦田'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('参考图芯片可解析附件名并支持点击打开画廊预览', (tester) async {
    final dir = Directory.systemTemp.createTempSync('phase_ref_preview_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final refFile1 = File('${dir.path}/88979.jpg')..writeAsBytesSync(_validPng);
    final refFile2 = File('${dir.path}/style.png')..writeAsBytesSync(_validPng);
    final refAtt1 = Attachment(
      id: 'att-user-ref-1',
      kind: AttachmentKind.image,
      name: '88979.jpg',
      mimeType: 'image/png',
      size: _validPng.length,
      localPath: refFile1.path,
      createdAt: now,
    );
    final refAtt2 = Attachment(
      id: 'att-user-ref-2',
      kind: AttachmentKind.image,
      name: 'style.png',
      mimeType: 'image/png',
      size: _validPng.length,
      localPath: refFile2.path,
      createdAt: now,
    );
    final record = ToolCallRecord(
      id: 'tc-ref-click',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_image',
      arguments: const {
        'model': 'gemini-3-pro-image-preview',
        'prompt': '融合两张参考图风格重绘',
        'reference_images': ['att-user-ref-1', 'att-user-ref-2'],
      },
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.awaitingConfirmation,
      createdAt: now,
    );

    List<Attachment>? openedRefs;
    int? openedIndex;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ToolCard(
            record: record,
            conversationAttachments: {refAtt1.id: refAtt1, refAtt2.id: refAtt2},
            onOpenGallery: (images, idx, vm) {
              openedRefs = images;
              openedIndex = idx;
              expect(vm, isNull);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('gemini-3-pro-image-preview'), findsOneWidget);
    expect(find.text('参考 · 88979.jpg'), findsOneWidget);
    expect(find.text('参考 · style.png'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tool-media-ref-1')));
    await tester.pump();
    expect(openedRefs?.map((a) => a.id).toList(), [
      'att-user-ref-1',
      'att-user-ref-2',
    ]);
    expect(openedIndex, 1);
    expect(tester.takeException(), isNull);
  });

  test('mediaGenerationRecordLabel 与纯文本解包覆写校验', () {
    final record = ToolCallRecord(
      id: 'tc-r',
      runId: 'r1',
      assistantMessageId: 'm1',
      toolName: 'generate_video',
      arguments: const {'resume_task_id': 'job-77'},
      channel: ExecutionChannel.app,
      defaultPolicy: ToolPolicy.ask,
      status: ToolCallStatus.succeeded,
      result: jsonEncode({
        'kind': 'generate_video',
        'taskId': 'job-77',
        'durationSeconds': 6,
      }),
      createdAt: now,
    );
    expect(mediaGenerationRecordLabel(record), '查询视频任务');
    expect(mediaGenerationDetail(record), '任务 job-77');
    expect(
      presentMediaGenerationOutput(
        record,
        jsonDecode(record.result!) as Map<String, dynamic>,
      ),
      contains('已生成视频'),
    );
  });
}
