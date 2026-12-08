//! FRB v2 bindings for `phase-doc` (incremental BlockIR + zero-copy UTF-16 `Uint32List`).
//!
//! Uses unit enums + plain typed structs so FRB v2 generates zero-dependency Dart classes
//! without requiring `freezed`, while transferring all highlight and word-diff arrays as
//! zero-copy `Uint32List`.

use phase_doc::highlight::{highlight_code, language_for_path};
use phase_doc::ir::{
    BlockOp, BlockPayload, CalloutVariant, ChartPointIR, ChartSeriesIR, ChartType, DiagramEngine,
    DiffHunkIR, DiffLineIR, DiffLineKind, DocPatch, FootnoteEntryIR, InlineSpanIR, ListItemIR,
    MediaKind, RenderBlock, TableAlignment, TableCellIR,
};
use phase_doc::{
    close_doc_session, create_doc_session, finish_doc_session, parse_markdown_cached,
    push_doc_delta, set_doc_text,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiInlineKind {
    Plain,
    Styled,
    InlineCode,
    Link,
    InlineMath,
    Citation,
    InlineImage,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiBlockKind {
    Paragraph,
    Heading,
    List,
    BlockQuote,
    Callout,
    ThematicBreak,
    CodeBlock,
    DiffBlock,
    MathBlock,
    TableBlock,
    MediaBlock,
    DiagramBlock,
    ChartBlock,
    DetailsBlock,
    FootnoteList,
    WidgetBlock,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiBlockOpKind {
    SettleUpTo,
    UpsertBlock,
    Truncate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiCalloutVariant {
    Note,
    Tip,
    Important,
    Warning,
    Caution,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiTableAlignment {
    None,
    Left,
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiMediaKind {
    Image,
    Audio,
    Video,
    File,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiDiagramEngine {
    Mermaid,
    Svg,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiChartType {
    Line,
    Bar,
    Area,
    Pie,
    Donut,
    Scatter,
    Radar,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FfiDiffLineKind {
    Context,
    Added,
    Removed,
}

#[derive(Debug, Clone)]
pub struct FfiInlineSpan {
    pub kind: FfiInlineKind,
    /// Primary text (plain/styled text, code, link label, latex, citation label, image alt).
    pub text: String,
    /// Secondary string (link url, citation ref_id, image src).
    pub secondary: String,
    pub title: Option<String>,
    pub style_flags: u8,
    pub u16_start: u32,
    pub u16_end: u32,
}

#[derive(Debug, Clone)]
pub struct FfiListItem {
    pub depth: u8,
    pub ordinal: u32,
    pub checked: Option<bool>,
    pub text: String,
    pub inlines: Vec<FfiInlineSpan>,
    pub children: Vec<FfiRenderBlock>,
}

#[derive(Debug, Clone)]
pub struct FfiTableCell {
    pub text: String,
    pub inlines: Vec<FfiInlineSpan>,
}

#[derive(Debug, Clone)]
pub struct FfiTableRow {
    pub cells: Vec<FfiTableCell>,
}

#[derive(Debug, Clone)]
pub struct FfiDiffLine {
    pub kind: FfiDiffLineKind,
    pub old_line: Option<u32>,
    pub new_line: Option<u32>,
    pub text: String,
    pub word_highlights: Vec<u32>,
}

#[derive(Debug, Clone)]
pub struct FfiDiffHunk {
    pub header: String,
    pub lines: Vec<FfiDiffLine>,
}

#[derive(Debug, Clone)]
pub struct FfiChartPoint {
    pub x: f64,
    pub y: f64,
    pub label: Option<String>,
}

#[derive(Debug, Clone)]
pub struct FfiChartSeries {
    pub name: String,
    pub values: Vec<f64>,
    pub points: Vec<FfiChartPoint>,
    pub color_slot: u8,
}

#[derive(Debug, Clone)]
pub struct FfiFootnoteEntry {
    pub id: String,
    pub label: String,
    pub url: Option<String>,
    pub text: String,
    pub children: Vec<FfiRenderBlock>,
}

/// Flat strongly-typed representation of any of the 16 `BlockPayload` variants.
#[derive(Debug, Clone)]
pub struct FfiRenderBlock {
    pub block_id: u64,
    pub rev: u32,
    pub settled: bool,
    pub source_u16_start: u32,
    pub source_u16_end: u32,
    pub kind: FfiBlockKind,
    // Scalar payload fields interpreted per `kind`:
    pub text: String,
    pub secondary: String,
    pub meta: String,
    pub title: Option<String>,
    pub error_hint: Option<String>,
    pub x_label: Option<String>,
    pub y_label: Option<String>,
    pub closed: bool,
    pub valid: bool,
    pub flag: bool,
    pub num_a: u32,
    pub num_b: u32,
    pub callout_variant: FfiCalloutVariant,
    pub media_kind: FfiMediaKind,
    pub diagram_engine: FfiDiagramEngine,
    pub chart_type: FfiChartType,
    // Zero-copy & structured collections:
    pub highlights: Vec<u32>,
    pub inlines: Vec<FfiInlineSpan>,
    pub list_items: Vec<FfiListItem>,
    pub table_alignments: Vec<FfiTableAlignment>,
    pub table_headers: Vec<FfiTableCell>,
    pub table_rows: Vec<FfiTableRow>,
    pub diff_hunks: Vec<FfiDiffHunk>,
    pub categories: Vec<String>,
    pub chart_series: Vec<FfiChartSeries>,
    pub footnotes: Vec<FfiFootnoteEntry>,
    pub children: Vec<FfiRenderBlock>,
}

#[derive(Debug, Clone)]
pub struct FfiBlockOp {
    pub kind: FfiBlockOpKind,
    pub index_or_count: u32,
    pub block: Option<FfiRenderBlock>,
}

#[derive(Debug, Clone)]
pub struct FfiDocPatch {
    pub session_id: u64,
    pub doc_rev: u64,
    pub settled_count: u32,
    pub ops: Vec<FfiBlockOp>,
}

// --- Conversions ---

impl From<InlineSpanIR> for FfiInlineSpan {
    fn from(s: InlineSpanIR) -> Self {
        match s {
            InlineSpanIR::Plain { text, u16_start, u16_end } => Self {
                kind: FfiInlineKind::Plain,
                text,
                secondary: String::new(),
                title: None,
                style_flags: 0,
                u16_start,
                u16_end,
            },
            InlineSpanIR::Styled { text, style_flags, u16_start, u16_end } => Self {
                kind: FfiInlineKind::Styled,
                text,
                secondary: String::new(),
                title: None,
                style_flags,
                u16_start,
                u16_end,
            },
            InlineSpanIR::InlineCode { code, u16_start, u16_end } => Self {
                kind: FfiInlineKind::InlineCode,
                text: code,
                secondary: String::new(),
                title: None,
                style_flags: 0,
                u16_start,
                u16_end,
            },
            InlineSpanIR::Link { label, url, title, style_flags, u16_start, u16_end } => Self {
                kind: FfiInlineKind::Link,
                text: label,
                secondary: url,
                title,
                style_flags,
                u16_start,
                u16_end,
            },
            InlineSpanIR::InlineMath { latex, u16_start, u16_end } => Self {
                kind: FfiInlineKind::InlineMath,
                text: latex,
                secondary: String::new(),
                title: None,
                style_flags: 0,
                u16_start,
                u16_end,
            },
            InlineSpanIR::Citation { ref_id, label, u16_start, u16_end } => Self {
                kind: FfiInlineKind::Citation,
                text: label,
                secondary: ref_id,
                title: None,
                style_flags: 0,
                u16_start,
                u16_end,
            },
            InlineSpanIR::InlineImage { src, alt, title, u16_start, u16_end } => Self {
                kind: FfiInlineKind::InlineImage,
                text: alt,
                secondary: src,
                title,
                style_flags: 0,
                u16_start,
                u16_end,
            },
        }
    }
}

impl From<ListItemIR> for FfiListItem {
    fn from(item: ListItemIR) -> Self {
        Self {
            depth: item.depth,
            ordinal: item.ordinal,
            checked: item.checked,
            text: item.text,
            inlines: item.inlines.into_iter().map(Into::into).collect(),
            children: item.children.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<TableCellIR> for FfiTableCell {
    fn from(c: TableCellIR) -> Self {
        Self {
            text: c.text,
            inlines: c.inlines.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<DiffLineIR> for FfiDiffLine {
    fn from(l: DiffLineIR) -> Self {
        Self {
            kind: match l.kind {
                DiffLineKind::Context => FfiDiffLineKind::Context,
                DiffLineKind::Added => FfiDiffLineKind::Added,
                DiffLineKind::Removed => FfiDiffLineKind::Removed,
            },
            old_line: l.old_line,
            new_line: l.new_line,
            text: l.text,
            word_highlights: l.word_highlights,
        }
    }
}

impl From<DiffHunkIR> for FfiDiffHunk {
    fn from(h: DiffHunkIR) -> Self {
        Self {
            header: h.header,
            lines: h.lines.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<ChartPointIR> for FfiChartPoint {
    fn from(p: ChartPointIR) -> Self {
        Self { x: p.x, y: p.y, label: p.label }
    }
}

impl From<ChartSeriesIR> for FfiChartSeries {
    fn from(s: ChartSeriesIR) -> Self {
        Self {
            name: s.name,
            values: s.values,
            points: s.points.into_iter().map(Into::into).collect(),
            color_slot: s.color_slot,
        }
    }
}

impl From<FootnoteEntryIR> for FfiFootnoteEntry {
    fn from(e: FootnoteEntryIR) -> Self {
        Self {
            id: e.id,
            label: e.label,
            url: e.url,
            text: e.text,
            children: e.children.into_iter().map(Into::into).collect(),
        }
    }
}

fn empty_block(b: &RenderBlock, kind: FfiBlockKind) -> FfiRenderBlock {
    FfiRenderBlock {
        block_id: b.block_id,
        rev: b.rev,
        settled: b.settled,
        source_u16_start: b.source_u16_start,
        source_u16_end: b.source_u16_end,
        kind,
        text: String::new(),
        secondary: String::new(),
        meta: String::new(),
        title: None,
        error_hint: None,
        x_label: None,
        y_label: None,
        closed: true,
        valid: true,
        flag: false,
        num_a: 0,
        num_b: 0,
        callout_variant: FfiCalloutVariant::Note,
        media_kind: FfiMediaKind::Image,
        diagram_engine: FfiDiagramEngine::Mermaid,
        chart_type: FfiChartType::Line,
        highlights: Vec::new(),
        inlines: Vec::new(),
        list_items: Vec::new(),
        table_alignments: Vec::new(),
        table_headers: Vec::new(),
        table_rows: Vec::new(),
        diff_hunks: Vec::new(),
        categories: Vec::new(),
        chart_series: Vec::new(),
        footnotes: Vec::new(),
        children: Vec::new(),
    }
}

impl From<RenderBlock> for FfiRenderBlock {
    fn from(b: RenderBlock) -> Self {
        let mut out = empty_block(&b, FfiBlockKind::Paragraph);
        match b.payload {
            BlockPayload::Paragraph { text, inlines } => {
                out.kind = FfiBlockKind::Paragraph;
                out.text = text;
                out.inlines = inlines.into_iter().map(Into::into).collect();
            }
            BlockPayload::Heading { level, text, inlines, anchor_id } => {
                out.kind = FfiBlockKind::Heading;
                out.num_a = level as u32;
                out.text = text;
                out.secondary = anchor_id;
                out.inlines = inlines.into_iter().map(Into::into).collect();
            }
            BlockPayload::List { ordered, start, items } => {
                out.kind = FfiBlockKind::List;
                out.flag = ordered;
                out.num_a = start;
                out.list_items = items.into_iter().map(Into::into).collect();
            }
            BlockPayload::BlockQuote { children } => {
                out.kind = FfiBlockKind::BlockQuote;
                out.children = children.into_iter().map(Into::into).collect();
            }
            BlockPayload::Callout { variant, title, children } => {
                out.kind = FfiBlockKind::Callout;
                out.callout_variant = match variant {
                    CalloutVariant::Note => FfiCalloutVariant::Note,
                    CalloutVariant::Tip => FfiCalloutVariant::Tip,
                    CalloutVariant::Important => FfiCalloutVariant::Important,
                    CalloutVariant::Warning => FfiCalloutVariant::Warning,
                    CalloutVariant::Caution => FfiCalloutVariant::Caution,
                };
                out.title = title;
                out.children = children.into_iter().map(Into::into).collect();
            }
            BlockPayload::ThematicBreak => {
                out.kind = FfiBlockKind::ThematicBreak;
            }
            BlockPayload::CodeBlock { lang, meta, code, line_count, closed, highlights } => {
                out.kind = FfiBlockKind::CodeBlock;
                out.text = code;
                out.secondary = lang;
                out.meta = meta;
                out.num_a = line_count;
                out.closed = closed;
                out.highlights = highlights;
            }
            BlockPayload::DiffBlock { file_path, hunks, raw_source, additions, deletions, closed } => {
                out.kind = FfiBlockKind::DiffBlock;
                out.title = file_path;
                out.text = raw_source;
                out.num_a = additions;
                out.num_b = deletions;
                out.closed = closed;
                out.diff_hunks = hunks.into_iter().map(Into::into).collect();
            }
            BlockPayload::MathBlock { latex, closed } => {
                out.kind = FfiBlockKind::MathBlock;
                out.text = latex;
                out.closed = closed;
            }
            BlockPayload::TableBlock { alignments, headers, rows, col_count } => {
                out.kind = FfiBlockKind::TableBlock;
                out.num_a = col_count;
                out.table_alignments = alignments
                    .into_iter()
                    .map(|a| match a {
                        TableAlignment::None => FfiTableAlignment::None,
                        TableAlignment::Left => FfiTableAlignment::Left,
                        TableAlignment::Center => FfiTableAlignment::Center,
                        TableAlignment::Right => FfiTableAlignment::Right,
                    })
                    .collect();
                out.table_headers = headers.into_iter().map(Into::into).collect();
                out.table_rows = rows
                    .into_iter()
                    .map(|cells| FfiTableRow {
                        cells: cells.into_iter().map(Into::into).collect(),
                    })
                    .collect();
            }
            BlockPayload::MediaBlock { kind, src, alt, title } => {
                out.kind = FfiBlockKind::MediaBlock;
                out.media_kind = match kind {
                    MediaKind::Image => FfiMediaKind::Image,
                    MediaKind::Audio => FfiMediaKind::Audio,
                    MediaKind::Video => FfiMediaKind::Video,
                    MediaKind::File => FfiMediaKind::File,
                };
                out.secondary = src;
                out.text = alt;
                out.title = title;
            }
            BlockPayload::DiagramBlock {
                engine,
                diagram_type,
                source,
                view_box,
                valid,
                error_hint,
                closed,
            } => {
                out.kind = FfiBlockKind::DiagramBlock;
                out.diagram_engine = match engine {
                    DiagramEngine::Mermaid => FfiDiagramEngine::Mermaid,
                    DiagramEngine::Svg => FfiDiagramEngine::Svg,
                };
                out.secondary = diagram_type;
                out.text = source;
                out.title = view_box;
                out.valid = valid;
                out.error_hint = error_hint;
                out.closed = closed;
            }
            BlockPayload::ChartBlock {
                chart_type,
                title,
                x_label,
                y_label,
                categories,
                series,
                valid,
                error_hint,
                raw_source,
                closed,
            } => {
                out.kind = FfiBlockKind::ChartBlock;
                out.chart_type = match chart_type {
                    ChartType::Line => FfiChartType::Line,
                    ChartType::Bar => FfiChartType::Bar,
                    ChartType::Area => FfiChartType::Area,
                    ChartType::Pie => FfiChartType::Pie,
                    ChartType::Donut => FfiChartType::Donut,
                    ChartType::Scatter => FfiChartType::Scatter,
                    ChartType::Radar => FfiChartType::Radar,
                };
                out.title = title;
                out.x_label = x_label;
                out.y_label = y_label;
                out.categories = categories;
                out.chart_series = series.into_iter().map(Into::into).collect();
                out.valid = valid;
                out.error_hint = error_hint;
                out.text = raw_source;
                out.closed = closed;
            }
            BlockPayload::DetailsBlock { summary, default_open, children, closed } => {
                out.kind = FfiBlockKind::DetailsBlock;
                out.text = summary;
                out.flag = default_open;
                out.closed = closed;
                out.children = children.into_iter().map(Into::into).collect();
            }
            BlockPayload::FootnoteList { entries } => {
                out.kind = FfiBlockKind::FootnoteList;
                out.footnotes = entries.into_iter().map(Into::into).collect();
            }
            BlockPayload::WidgetBlock {
                widget_type,
                props_json,
                fallback_text,
                valid,
                error_hint,
                closed,
            } => {
                out.kind = FfiBlockKind::WidgetBlock;
                out.secondary = widget_type;
                out.meta = props_json;
                out.text = fallback_text;
                out.valid = valid;
                out.error_hint = error_hint;
                out.closed = closed;
            }
        }
        out
    }
}

impl From<DocPatch> for FfiDocPatch {
    fn from(p: DocPatch) -> Self {
        Self {
            session_id: p.session_id,
            doc_rev: p.doc_rev,
            settled_count: p.settled_count,
            ops: p
                .ops
                .into_iter()
                .map(|op| match op {
                    BlockOp::SettleUpTo { count } => FfiBlockOp {
                        kind: FfiBlockOpKind::SettleUpTo,
                        index_or_count: count,
                        block: None,
                    },
                    BlockOp::UpsertBlock { index, block } => FfiBlockOp {
                        kind: FfiBlockOpKind::UpsertBlock,
                        index_or_count: index,
                        block: Some(block.into()),
                    },
                    BlockOp::Truncate { len } => FfiBlockOp {
                        kind: FfiBlockOpKind::Truncate,
                        index_or_count: len,
                        block: None,
                    },
                })
                .collect(),
        }
    }
}

// --- Exported FRB v2 Sync & Async Entrypoints ---

#[flutter_rust_bridge::frb(sync)]
pub fn doc_session_create() -> u64 {
    create_doc_session()
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_session_push_delta(session_id: u64, chunk: String) -> Option<FfiDocPatch> {
    push_doc_delta(session_id, &chunk).map(Into::into)
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_session_set_text(
    session_id: u64,
    text: String,
    finished: bool,
) -> Option<FfiDocPatch> {
    set_doc_text(session_id, &text, finished).map(Into::into)
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_session_finish(session_id: u64) -> Option<FfiDocPatch> {
    finish_doc_session(session_id).map(Into::into)
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_session_close(session_id: u64) {
    close_doc_session(session_id);
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_parse_full_sync(text: String) -> Vec<FfiRenderBlock> {
    parse_markdown_cached(&text).into_iter().map(Into::into).collect()
}

/// Async off-UI-thread full parse for ultra-large documents (> 64 KiB).
pub async fn doc_parse_full_async(text: String) -> Vec<FfiRenderBlock> {
    tokio::task::spawn_blocking(move || {
        parse_markdown_cached(&text).into_iter().map(Into::into).collect()
    })
    .await
    .unwrap_or_default()
}

/// Zero-copy UTF-16 highlight triples `[u16_start, u16_end, slot_id, ...]` (`Uint32List` in Dart).
#[flutter_rust_bridge::frb(sync)]
pub fn doc_highlight_code_sync(language: Option<String>, code: String) -> Vec<u32> {
    highlight_code(language.as_deref(), &code)
}

#[flutter_rust_bridge::frb(sync)]
pub fn doc_language_for_path(path: String) -> Option<String> {
    language_for_path(&path).map(|s| s.to_string())
}
