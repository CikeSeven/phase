import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/native/api/doc_api.dart' as ffi;

/// Inline style bitflags aligned with Rust `phase-doc`.
abstract final class InlineStyleFlags {
  static const int bold = 1 << 0;
  static const int italic = 1 << 1;
  static const int strike = 1 << 2;
  static const int underline = 1 << 3;
  static const int mark = 1 << 4;
}

/// Incremental document patch emitted by `phase-doc`.
@immutable
final class DocPatch {
  const DocPatch({
    required this.sessionId,
    required this.docRev,
    required this.settledCount,
    required this.ops,
  });

  final int sessionId;
  final int docRev;
  final int settledCount;
  final List<BlockOp> ops;

  factory DocPatch.fromFfi(ffi.FfiDocPatch raw) => DocPatch(
    sessionId: raw.sessionId.toInt(),
    docRev: raw.docRev.toInt(),
    settledCount: raw.settledCount,
    ops: [for (final op in raw.ops) BlockOp.fromFfi(op)],
  );
}

sealed class BlockOp {
  const BlockOp();

  factory BlockOp.fromFfi(ffi.FfiBlockOp raw) => switch (raw.kind) {
    ffi.FfiBlockOpKind.settleUpTo => SettleUpToOp(raw.indexOrCount),
    ffi.FfiBlockOpKind.upsertBlock => UpsertBlockOp(
      index: raw.indexOrCount,
      block: RenderBlock.fromFfi(raw.block!),
    ),
    ffi.FfiBlockOpKind.truncate => TruncateBlocksOp(raw.indexOrCount),
  };
}

final class SettleUpToOp extends BlockOp {
  const SettleUpToOp(this.count);
  final int count;
}

final class UpsertBlockOp extends BlockOp {
  const UpsertBlockOp({required this.index, required this.block});
  final int index;
  final RenderBlock block;
}

final class TruncateBlocksOp extends BlockOp {
  const TruncateBlocksOp(this.length);
  final int length;
}

enum CalloutVariantIR { note, tip, important, warning, caution }

enum TableAlignmentIR { none, left, center, right }

enum MediaKindIR { image, audio, video, file }

enum DiagramEngineIR { mermaid, svg }

enum ChartTypeIR { line, bar, area, pie, donut, scatter, radar }

enum DiffLineKindIR { context, added, removed }

sealed class InlineSpanIR {
  const InlineSpanIR({required this.u16Start, required this.u16End});

  final int u16Start;
  final int u16End;

  factory InlineSpanIR.fromFfi(ffi.FfiInlineSpan raw) => switch (raw.kind) {
    ffi.FfiInlineKind.plain => PlainInlineIR(
      text: raw.text,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.styled => StyledInlineIR(
      text: raw.text,
      styleFlags: raw.styleFlags,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.inlineCode => InlineCodeIR(
      code: raw.text,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.link => LinkInlineIR(
      label: raw.text,
      url: raw.secondary,
      title: raw.title,
      styleFlags: raw.styleFlags,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.inlineMath => InlineMathIR(
      latex: raw.text,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.citation => CitationInlineIR(
      refId: raw.secondary,
      label: raw.text,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
    ffi.FfiInlineKind.inlineImage => InlineImageIR(
      src: raw.secondary,
      alt: raw.text,
      title: raw.title,
      u16Start: raw.u16Start,
      u16End: raw.u16End,
    ),
  };
}

final class PlainInlineIR extends InlineSpanIR {
  const PlainInlineIR({
    required this.text,
    required super.u16Start,
    required super.u16End,
  });
  final String text;
}

final class StyledInlineIR extends InlineSpanIR {
  const StyledInlineIR({
    required this.text,
    required this.styleFlags,
    required super.u16Start,
    required super.u16End,
  });
  final String text;
  final int styleFlags;
}

final class InlineCodeIR extends InlineSpanIR {
  const InlineCodeIR({
    required this.code,
    required super.u16Start,
    required super.u16End,
  });
  final String code;
}

final class LinkInlineIR extends InlineSpanIR {
  const LinkInlineIR({
    required this.label,
    required this.url,
    this.title,
    required this.styleFlags,
    required super.u16Start,
    required super.u16End,
  });
  final String label;
  final String url;
  final String? title;
  final int styleFlags;
}

final class InlineMathIR extends InlineSpanIR {
  const InlineMathIR({
    required this.latex,
    required super.u16Start,
    required super.u16End,
  });
  final String latex;
}

final class CitationInlineIR extends InlineSpanIR {
  const CitationInlineIR({
    required this.refId,
    required this.label,
    required super.u16Start,
    required super.u16End,
  });
  final String refId;
  final String label;
}

final class InlineImageIR extends InlineSpanIR {
  const InlineImageIR({
    required this.src,
    required this.alt,
    this.title,
    required super.u16Start,
    required super.u16End,
  });
  final String src;
  final String alt;
  final String? title;
}

@immutable
final class ListItemIR {
  const ListItemIR({
    required this.depth,
    required this.ordinal,
    this.checked,
    required this.text,
    required this.inlines,
    required this.children,
  });

  final int depth;
  final int ordinal;
  final bool? checked;
  final String text;
  final List<InlineSpanIR> inlines;
  final List<RenderBlock> children;

  factory ListItemIR.fromFfi(ffi.FfiListItem raw) => ListItemIR(
    depth: raw.depth,
    ordinal: raw.ordinal,
    checked: raw.checked,
    text: raw.text,
    inlines: [for (final s in raw.inlines) InlineSpanIR.fromFfi(s)],
    children: [for (final c in raw.children) RenderBlock.fromFfi(c)],
  );
}

@immutable
final class TableCellIR {
  const TableCellIR({required this.text, required this.inlines});

  final String text;
  final List<InlineSpanIR> inlines;

  factory TableCellIR.fromFfi(ffi.FfiTableCell raw) => TableCellIR(
    text: raw.text,
    inlines: [for (final s in raw.inlines) InlineSpanIR.fromFfi(s)],
  );
}

@immutable
final class DiffLineIR {
  const DiffLineIR({
    required this.kind,
    this.oldLine,
    this.newLine,
    required this.text,
    required this.wordHighlights,
  });

  final DiffLineKindIR kind;
  final int? oldLine;
  final int? newLine;
  final String text;
  final Uint32List wordHighlights;

  factory DiffLineIR.fromFfi(ffi.FfiDiffLine raw) => DiffLineIR(
    kind: switch (raw.kind) {
      ffi.FfiDiffLineKind.context => DiffLineKindIR.context,
      ffi.FfiDiffLineKind.added => DiffLineKindIR.added,
      ffi.FfiDiffLineKind.removed => DiffLineKindIR.removed,
    },
    oldLine: raw.oldLine,
    newLine: raw.newLine,
    text: raw.text,
    wordHighlights: raw.wordHighlights,
  );
}

@immutable
final class DiffHunkIR {
  const DiffHunkIR({required this.header, required this.lines});

  final String header;
  final List<DiffLineIR> lines;

  factory DiffHunkIR.fromFfi(ffi.FfiDiffHunk raw) => DiffHunkIR(
    header: raw.header,
    lines: [for (final l in raw.lines) DiffLineIR.fromFfi(l)],
  );
}

@immutable
final class ChartPointIR {
  const ChartPointIR({required this.x, required this.y, this.label});

  final double x;
  final double y;
  final String? label;

  factory ChartPointIR.fromFfi(ffi.FfiChartPoint raw) =>
      ChartPointIR(x: raw.x, y: raw.y, label: raw.label);
}

@immutable
final class ChartSeriesIR {
  const ChartSeriesIR({
    required this.name,
    required this.values,
    required this.points,
    required this.colorSlot,
  });

  final String name;
  final Float64List values;
  final List<ChartPointIR> points;
  final int colorSlot;

  factory ChartSeriesIR.fromFfi(ffi.FfiChartSeries raw) => ChartSeriesIR(
    name: raw.name,
    values: raw.values,
    points: [for (final p in raw.points) ChartPointIR.fromFfi(p)],
    colorSlot: raw.colorSlot,
  );
}

@immutable
final class FootnoteEntryIR {
  const FootnoteEntryIR({
    required this.id,
    required this.label,
    this.url,
    required this.text,
    required this.children,
  });

  final String id;
  final String label;
  final String? url;
  final String text;
  final List<RenderBlock> children;

  factory FootnoteEntryIR.fromFfi(ffi.FfiFootnoteEntry raw) => FootnoteEntryIR(
    id: raw.id,
    label: raw.label,
    url: raw.url,
    text: raw.text,
    children: [for (final c in raw.children) RenderBlock.fromFfi(c)],
  );
}

sealed class BlockPayload {
  const BlockPayload();
}

final class ParagraphBlockPayload extends BlockPayload {
  const ParagraphBlockPayload({required this.text, required this.inlines});
  final String text;
  final List<InlineSpanIR> inlines;
}

final class HeadingBlockPayload extends BlockPayload {
  const HeadingBlockPayload({
    required this.level,
    required this.text,
    required this.inlines,
    required this.anchorId,
  });
  final int level;
  final String text;
  final List<InlineSpanIR> inlines;
  final String anchorId;
}

final class ListBlockPayload extends BlockPayload {
  const ListBlockPayload({
    required this.ordered,
    required this.start,
    required this.items,
  });
  final bool ordered;
  final int start;
  final List<ListItemIR> items;
}

final class BlockQuotePayload extends BlockPayload {
  const BlockQuotePayload({required this.children});
  final List<RenderBlock> children;
}

final class CalloutBlockPayload extends BlockPayload {
  const CalloutBlockPayload({
    required this.variant,
    this.title,
    required this.children,
  });
  final CalloutVariantIR variant;
  final String? title;
  final List<RenderBlock> children;
}

final class ThematicBreakPayload extends BlockPayload {
  const ThematicBreakPayload();
}

final class CodeBlockPayload extends BlockPayload {
  const CodeBlockPayload({
    required this.lang,
    required this.meta,
    required this.code,
    required this.lineCount,
    required this.closed,
    required this.highlights,
  });
  final String lang;
  final String meta;
  final String code;
  final int lineCount;
  final bool closed;
  final Uint32List highlights;
}

final class DiffBlockPayload extends BlockPayload {
  const DiffBlockPayload({
    this.filePath,
    required this.hunks,
    required this.rawSource,
    required this.additions,
    required this.deletions,
    required this.closed,
  });
  final String? filePath;
  final List<DiffHunkIR> hunks;
  final String rawSource;
  final int additions;
  final int deletions;
  final bool closed;
}

final class MathBlockPayload extends BlockPayload {
  const MathBlockPayload({required this.latex, required this.closed});
  final String latex;
  final bool closed;
}

final class TableBlockPayload extends BlockPayload {
  const TableBlockPayload({
    required this.alignments,
    required this.headers,
    required this.rows,
    required this.colCount,
  });
  final List<TableAlignmentIR> alignments;
  final List<TableCellIR> headers;
  final List<List<TableCellIR>> rows;
  final int colCount;
}

final class MediaBlockPayload extends BlockPayload {
  const MediaBlockPayload({
    required this.kind,
    required this.src,
    required this.alt,
    this.title,
  });
  final MediaKindIR kind;
  final String src;
  final String alt;
  final String? title;
}

final class DiagramBlockPayload extends BlockPayload {
  const DiagramBlockPayload({
    required this.engine,
    required this.diagramType,
    required this.source,
    this.viewBox,
    required this.valid,
    this.errorHint,
    required this.closed,
  });
  final DiagramEngineIR engine;
  final String diagramType;
  final String source;
  final String? viewBox;
  final bool valid;
  final String? errorHint;
  final bool closed;
}

final class ChartBlockPayload extends BlockPayload {
  const ChartBlockPayload({
    required this.chartType,
    this.title,
    this.xLabel,
    this.yLabel,
    required this.categories,
    required this.series,
    required this.valid,
    this.errorHint,
    required this.rawSource,
    required this.closed,
  });
  final ChartTypeIR chartType;
  final String? title;
  final String? xLabel;
  final String? yLabel;
  final List<String> categories;
  final List<ChartSeriesIR> series;
  final bool valid;
  final String? errorHint;
  final String rawSource;
  final bool closed;
}

final class DetailsBlockPayload extends BlockPayload {
  const DetailsBlockPayload({
    required this.summary,
    required this.defaultOpen,
    required this.children,
    required this.closed,
  });
  final String summary;
  final bool defaultOpen;
  final List<RenderBlock> children;
  final bool closed;
}

final class FootnoteListPayload extends BlockPayload {
  const FootnoteListPayload({required this.entries});
  final List<FootnoteEntryIR> entries;
}

final class WidgetBlockPayload extends BlockPayload {
  const WidgetBlockPayload({
    required this.widgetType,
    required this.propsJson,
    required this.fallbackText,
    required this.valid,
    this.errorHint,
    required this.closed,
  });
  final String widgetType;
  final String propsJson;
  final String fallbackText;
  final bool valid;
  final String? errorHint;
  final bool closed;
}

@immutable
final class RenderBlock {
  const RenderBlock({
    required this.blockId,
    required this.rev,
    required this.settled,
    required this.sourceU16Start,
    required this.sourceU16End,
    required this.payload,
  });

  final int blockId;
  final int rev;
  final bool settled;
  final int sourceU16Start;
  final int sourceU16End;
  final BlockPayload payload;

  RenderBlock copyWith({bool? settled}) => RenderBlock(
    blockId: blockId,
    rev: rev,
    settled: settled ?? this.settled,
    sourceU16Start: sourceU16Start,
    sourceU16End: sourceU16End,
    payload: payload,
  );

  /// Extracts readable plain text for search jump matching or fallback copying.
  String get plainText => switch (payload) {
    ParagraphBlockPayload(:final text) => text,
    HeadingBlockPayload(:final text) => text,
    ListBlockPayload(:final items) => items.map((e) => e.text).join('\n'),
    BlockQuotePayload(:final children) =>
      children.map((c) => c.plainText).join('\n'),
    CalloutBlockPayload(:final title, :final children) => [
      ?title,
      for (final c in children) c.plainText,
    ].join('\n'),
    ThematicBreakPayload() => '',
    CodeBlockPayload(:final code) => code,
    DiffBlockPayload(:final rawSource) => rawSource,
    MathBlockPayload(:final latex) => latex,
    TableBlockPayload(:final headers, :final rows) => [
      headers.map((h) => h.text).join(' | '),
      for (final r in rows) r.map((c) => c.text).join(' | '),
    ].join('\n'),
    MediaBlockPayload(:final alt, :final src) => alt.isNotEmpty ? alt : src,
    DiagramBlockPayload(:final source) => source,
    ChartBlockPayload(:final title, :final rawSource) =>
      title != null ? '$title\n$rawSource' : rawSource,
    DetailsBlockPayload(:final summary, :final children) => [
      summary,
      for (final c in children) c.plainText,
    ].join('\n'),
    FootnoteListPayload(:final entries) =>
      entries.map((e) => '${e.label}: ${e.text}').join('\n'),
    WidgetBlockPayload(:final fallbackText) => fallbackText,
  };

  factory RenderBlock.fromFfi(ffi.FfiRenderBlock raw) {
    final BlockPayload payload = switch (raw.kind) {
      ffi.FfiBlockKind.paragraph => ParagraphBlockPayload(
        text: raw.text,
        inlines: [for (final s in raw.inlines) InlineSpanIR.fromFfi(s)],
      ),
      ffi.FfiBlockKind.heading => HeadingBlockPayload(
        level: raw.numA,
        text: raw.text,
        inlines: [for (final s in raw.inlines) InlineSpanIR.fromFfi(s)],
        anchorId: raw.secondary,
      ),
      ffi.FfiBlockKind.list => ListBlockPayload(
        ordered: raw.flag,
        start: raw.numA,
        items: [for (final item in raw.listItems) ListItemIR.fromFfi(item)],
      ),
      ffi.FfiBlockKind.blockQuote => BlockQuotePayload(
        children: [for (final c in raw.children) RenderBlock.fromFfi(c)],
      ),
      ffi.FfiBlockKind.callout => CalloutBlockPayload(
        variant: switch (raw.calloutVariant) {
          ffi.FfiCalloutVariant.note => CalloutVariantIR.note,
          ffi.FfiCalloutVariant.tip => CalloutVariantIR.tip,
          ffi.FfiCalloutVariant.important => CalloutVariantIR.important,
          ffi.FfiCalloutVariant.warning => CalloutVariantIR.warning,
          ffi.FfiCalloutVariant.caution => CalloutVariantIR.caution,
        },
        title: raw.title,
        children: [for (final c in raw.children) RenderBlock.fromFfi(c)],
      ),
      ffi.FfiBlockKind.thematicBreak => const ThematicBreakPayload(),
      ffi.FfiBlockKind.codeBlock => CodeBlockPayload(
        lang: raw.secondary,
        meta: raw.meta,
        code: raw.text,
        lineCount: raw.numA,
        closed: raw.closed,
        highlights: raw.highlights,
      ),
      ffi.FfiBlockKind.diffBlock => DiffBlockPayload(
        filePath: raw.title,
        hunks: [for (final h in raw.diffHunks) DiffHunkIR.fromFfi(h)],
        rawSource: raw.text,
        additions: raw.numA,
        deletions: raw.numB,
        closed: raw.closed,
      ),
      ffi.FfiBlockKind.mathBlock => MathBlockPayload(
        latex: raw.text,
        closed: raw.closed,
      ),
      ffi.FfiBlockKind.tableBlock => TableBlockPayload(
        alignments: [
          for (final a in raw.tableAlignments)
            switch (a) {
              ffi.FfiTableAlignment.none => TableAlignmentIR.none,
              ffi.FfiTableAlignment.left => TableAlignmentIR.left,
              ffi.FfiTableAlignment.center => TableAlignmentIR.center,
              ffi.FfiTableAlignment.right => TableAlignmentIR.right,
            },
        ],
        headers: [for (final h in raw.tableHeaders) TableCellIR.fromFfi(h)],
        rows: [
          for (final r in raw.tableRows)
            [for (final c in r.cells) TableCellIR.fromFfi(c)],
        ],
        colCount: raw.numA,
      ),
      ffi.FfiBlockKind.mediaBlock => MediaBlockPayload(
        kind: switch (raw.mediaKind) {
          ffi.FfiMediaKind.image => MediaKindIR.image,
          ffi.FfiMediaKind.audio => MediaKindIR.audio,
          ffi.FfiMediaKind.video => MediaKindIR.video,
          ffi.FfiMediaKind.file => MediaKindIR.file,
        },
        src: raw.secondary,
        alt: raw.text,
        title: raw.title,
      ),
      ffi.FfiBlockKind.diagramBlock => DiagramBlockPayload(
        engine: switch (raw.diagramEngine) {
          ffi.FfiDiagramEngine.mermaid => DiagramEngineIR.mermaid,
          ffi.FfiDiagramEngine.svg => DiagramEngineIR.svg,
        },
        diagramType: raw.secondary,
        source: raw.text,
        viewBox: raw.title,
        valid: raw.valid,
        errorHint: raw.errorHint,
        closed: raw.closed,
      ),
      ffi.FfiBlockKind.chartBlock => ChartBlockPayload(
        chartType: switch (raw.chartType) {
          ffi.FfiChartType.line => ChartTypeIR.line,
          ffi.FfiChartType.bar => ChartTypeIR.bar,
          ffi.FfiChartType.area => ChartTypeIR.area,
          ffi.FfiChartType.pie => ChartTypeIR.pie,
          ffi.FfiChartType.donut => ChartTypeIR.donut,
          ffi.FfiChartType.scatter => ChartTypeIR.scatter,
          ffi.FfiChartType.radar => ChartTypeIR.radar,
        },
        title: raw.title,
        xLabel: raw.xLabel,
        yLabel: raw.yLabel,
        categories: raw.categories,
        series: [for (final s in raw.chartSeries) ChartSeriesIR.fromFfi(s)],
        valid: raw.valid,
        errorHint: raw.errorHint,
        rawSource: raw.text,
        closed: raw.closed,
      ),
      ffi.FfiBlockKind.detailsBlock => DetailsBlockPayload(
        summary: raw.text,
        defaultOpen: raw.flag,
        children: [for (final c in raw.children) RenderBlock.fromFfi(c)],
        closed: raw.closed,
      ),
      ffi.FfiBlockKind.footnoteList => FootnoteListPayload(
        entries: [for (final f in raw.footnotes) FootnoteEntryIR.fromFfi(f)],
      ),
      ffi.FfiBlockKind.widgetBlock => WidgetBlockPayload(
        widgetType: raw.secondary,
        propsJson: raw.meta,
        fallbackText: raw.text,
        valid: raw.valid,
        errorHint: raw.errorHint,
        closed: raw.closed,
      ),
    };
    return RenderBlock(
      blockId: raw.blockId.toInt(),
      rev: raw.rev,
      settled: raw.settled,
      sourceU16Start: raw.sourceU16Start,
      sourceU16End: raw.sourceU16End,
      payload: payload,
    );
  }
}

/// Applies a [DocPatch] in-place to a mutable block list.
void applyDocPatch(List<RenderBlock> target, DocPatch patch) {
  for (final op in patch.ops) {
    switch (op) {
      case UpsertBlockOp(:final index, :final block):
        if (index < target.length) {
          target[index] = block;
        } else if (index == target.length) {
          target.add(block);
        }
      case TruncateBlocksOp(:final length):
        if (length < target.length) {
          target.removeRange(length, target.length);
        }
      case SettleUpToOp(:final count):
        final limit = count < target.length ? count : target.length;
        for (var i = 0; i < limit; i++) {
          if (!target[i].settled) {
            target[i] = target[i].copyWith(settled: true);
          }
        }
    }
  }
}
