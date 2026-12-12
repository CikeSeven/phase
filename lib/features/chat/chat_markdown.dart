import 'package:flutter/material.dart';

import '../../core/native/phase_core.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../data/models/attachment.dart';
import 'chat_markdown_media.dart';
import 'rendering/block_ir.dart';
import 'rendering/block_renderer_registry.dart';

/// Quick O(N) check for whether a short string contains inline Markdown syntax.
bool markdownTextHasInlineSyntax(String text) {
  for (var i = 0; i < text.length; i++) {
    switch (text.codeUnitAt(i)) {
      case 0x2A: // *
      case 0x5F: // _
      case 0x60: // `
      case 0x5B: // [
      case 0x21: // !
      case 0x7E: // ~
      case 0x3D: // =
      case 0x24: // $
      case 0x3C: // <
      case 0x5C: // \
        return true;
    }
  }
  return text.contains('http://') || text.contains('https://');
}

/// High-performance multi-format AI message Markdown renderer backed by Rust `phase-doc`.
///
/// - During streaming (`streaming: true`), holds a persistent Rust `DocSession` so settled
///   prefix blocks are frozen in Rust AND memoized in Flutter (`BlockSlotWidget`), yielding
///   strictly O(tail) per-frame updates with 0dp closing stability.
/// - When completed (`streaming: false`), reuses the Rust LRU full-document cache or freezes
///   the active session in place with zero block remounting.
class ChatMarkdown extends StatefulWidget {
  const ChatMarkdown({
    required this.text,
    this.streaming = false,
    this.textColor,
    this.attachments,
    this.workingDirectory,
    this.allowedLocalRoots,
    this.guestPathMappings,
    this.preparsedBlocks,
    super.key,
  });

  static const double blockGap = AppSpacing.s;

  final String text;
  final bool streaming;
  final Color? textColor;
  final Map<String, Attachment>? attachments;
  final String? workingDirectory;
  final List<String>? allowedLocalRoots;
  final Map<String, String>? guestPathMappings;

  /// Optional pre-parsed [RenderBlock] list (bypasses FFI parse when supplied by parent).
  final List<RenderBlock>? preparsedBlocks;

  @override
  State<ChatMarkdown> createState() => _ChatMarkdownState();
}

class _ChatMarkdownState extends State<ChatMarkdown> {
  int? _sessionId;
  List<RenderBlock> _blocks = const [];
  Map<String, FootnoteEntryIR> _footnotesById = const {};

  @override
  void initState() {
    super.initState();
    _syncBlocks(initial: true);
  }

  @override
  void didUpdateWidget(ChatMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.preparsedBlocks, widget.preparsedBlocks) ||
        oldWidget.text != widget.text ||
        oldWidget.streaming != widget.streaming) {
      _syncBlocks(initial: false);
    }
  }

  @override
  void dispose() {
    final sid = _sessionId;
    if (sid != null && PhaseCore.isInitialized) {
      PhaseCore.doc.closeSession(sid);
    }
    super.dispose();
  }

  void _syncBlocks({required bool initial}) {
    final preparsed = widget.preparsedBlocks;
    if (preparsed != null) {
      _blocks = preparsed;
      _footnotesById = _collectFootnotes(_blocks);
      return;
    }

    final text = widget.text;
    if (text.isEmpty) {
      _blocks = const [];
      _footnotesById = const {};
      return;
    }

    if (!PhaseCore.isInitialized) {
      _blocks = [
        RenderBlock(
          blockId: 1,
          rev: 1,
          settled: !widget.streaming,
          sourceU16Start: 0,
          sourceU16End: text.length,
          payload: ParagraphBlockPayload(text: text, inlines: const []),
        ),
      ];
      _footnotesById = const {};
      return;
    }

    if (widget.streaming || _sessionId != null) {
      final sid = _sessionId ??= PhaseCore.doc.createSession();
      final patch = PhaseCore.doc.setText(
        sid,
        text,
        finished: !widget.streaming,
      );
      if (patch != null && patch.ops.isNotEmpty) {
        final next = List<RenderBlock>.of(_blocks);
        applyDocPatch(next, patch);
        _blocks = next;
        _footnotesById = _collectFootnotes(_blocks);
      }
      if (!widget.streaming) {
        PhaseCore.doc.closeSession(sid);
        _sessionId = null;
      }
      return;
    }

    _blocks = PhaseCore.doc.parseFullSync(text);
    _footnotesById = _collectFootnotes(_blocks);
  }

  static Map<String, FootnoteEntryIR> _collectFootnotes(
    List<RenderBlock> blocks,
  ) {
    Map<String, FootnoteEntryIR>? map;
    for (final block in blocks) {
      if (block.payload case final FootnoteListPayload fn) {
        map ??= <String, FootnoteEntryIR>{};
        for (final entry in fn.entries) {
          map[entry.id] = entry;
          map[entry.label] = entry;
        }
      }
    }
    return map ?? const {};
  }

  Widget _wrapMediaScope(BuildContext context, Widget child) {
    if (widget.attachments == null &&
        widget.workingDirectory == null &&
        widget.allowedLocalRoots == null &&
        widget.guestPathMappings == null) {
      return child;
    }
    final parent = ChatMarkdownMediaScope.maybeOf(context);
    return ChatMarkdownMediaScope(
      attachments: widget.attachments ?? parent?.attachments ?? const {},
      workingDirectory: widget.workingDirectory ?? parent?.workingDirectory,
      allowedLocalRoots:
          widget.allowedLocalRoots ?? parent?.allowedLocalRoots ?? const [],
      guestPathMappings:
          widget.guestPathMappings ?? parent?.guestPathMappings ?? const {},
      allowAndroidSharedStorage: parent?.allowAndroidSharedStorage ?? true,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_blocks.isEmpty) return const SizedBox.shrink();
    final qy = context.qy;
    final baseStyle = TextStyle(
      fontSize: 15,
      height: 24 / 15,
      fontWeight: FontWeight.w400,
      color: widget.textColor ?? qy.ink,
    );

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < _blocks.length; i++) ...[
          if (i > 0) const SizedBox(height: ChatMarkdown.blockGap),
          BlockSlotWidget(
            key: ValueKey('md-block-$i'),
            block: _blocks[i],
            baseTextStyle: baseStyle,
            streaming: widget.streaming && !_blocks[i].settled,
            footnotesById: _footnotesById,
          ),
        ],
      ],
    );
    return _wrapMediaScope(context, content);
  }
}

/// Renders a single pre-parsed [RenderBlock] directly inside a virtualized Sliver list
/// with zero Markdown re-parsing.
class ChatMarkdownBlockView extends StatelessWidget {
  const ChatMarkdownBlockView({
    required this.block,
    this.streaming = false,
    this.textColor,
    this.footnotesById = const {},
    super.key,
  });

  final RenderBlock block;
  final bool streaming;
  final Color? textColor;
  final Map<String, FootnoteEntryIR> footnotesById;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final baseStyle = TextStyle(
      fontSize: 15,
      height: 24 / 15,
      fontWeight: FontWeight.w400,
      color: textColor ?? qy.ink,
    );
    return BlockSlotWidget(
      key: ValueKey('blk-${block.blockId}'),
      block: block,
      baseTextStyle: baseStyle,
      streaming: streaming && !block.settled,
      footnotesById: footnotesById,
    );
  }
}
