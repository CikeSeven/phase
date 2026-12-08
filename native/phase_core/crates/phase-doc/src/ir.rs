//! Immutable BlockIR, InlineSpanIR, and incremental DocPatch data contract.

use serde::{Deserialize, Serialize};

/// Inline style bitflags shared across Rust and Dart.
pub const STYLE_BOLD: u8 = 1 << 0;
pub const STYLE_ITALIC: u8 = 1 << 1;
pub const STYLE_STRIKE: u8 = 1 << 2;
pub const STYLE_UNDERLINE: u8 = 1 << 3;
pub const STYLE_MARK: u8 = 1 << 4;

/// Incremental update emitted by `DocSession` for a streaming or parsed document.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DocPatch {
    pub session_id: u64,
    pub doc_rev: u64,
    pub settled_count: u32,
    pub ops: Vec<BlockOp>,
}

/// Atomic block-level patch operation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum BlockOp {
    SettleUpTo { count: u32 },
    UpsertBlock { index: u32, block: RenderBlock },
    Truncate { len: u32 },
}

/// Top-level or nested renderable document block with stable identity.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RenderBlock {
    pub block_id: u64,
    pub rev: u32,
    pub settled: bool,
    pub source_u16_start: u32,
    pub source_u16_end: u32,
    pub payload: BlockPayload,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CalloutVariant {
    Note,
    Tip,
    Important,
    Warning,
    Caution,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum TableAlignment {
    None,
    Left,
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MediaKind {
    Image,
    Audio,
    Video,
    File,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DiagramEngine {
    Mermaid,
    Svg,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ChartType {
    Line,
    Bar,
    Area,
    Pie,
    Donut,
    Scatter,
    Radar,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DiffLineKind {
    Context,
    Added,
    Removed,
}

/// Pre-parsed inline span with exact UTF-16 offsets relative to its parent block text.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum InlineSpanIR {
    Plain {
        text: String,
        u16_start: u32,
        u16_end: u32,
    },
    Styled {
        text: String,
        style_flags: u8,
        u16_start: u32,
        u16_end: u32,
    },
    InlineCode {
        code: String,
        u16_start: u32,
        u16_end: u32,
    },
    Link {
        label: String,
        url: String,
        title: Option<String>,
        style_flags: u8,
        u16_start: u32,
        u16_end: u32,
    },
    InlineMath {
        latex: String,
        u16_start: u32,
        u16_end: u32,
    },
    Citation {
        ref_id: String,
        label: String,
        u16_start: u32,
        u16_end: u32,
    },
    InlineImage {
        src: String,
        alt: String,
        title: Option<String>,
        u16_start: u32,
        u16_end: u32,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ListItemIR {
    pub depth: u8,
    pub ordinal: u32,
    pub checked: Option<bool>,
    pub text: String,
    pub inlines: Vec<InlineSpanIR>,
    pub children: Vec<RenderBlock>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TableCellIR {
    pub text: String,
    pub inlines: Vec<InlineSpanIR>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DiffLineIR {
    pub kind: DiffLineKind,
    pub old_line: Option<u32>,
    pub new_line: Option<u32>,
    pub text: String,
    /// Flat UTF-16 pairs `[start0, end0, start1, end1, ...]` marking intra-line word changes.
    pub word_highlights: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DiffHunkIR {
    pub header: String,
    pub lines: Vec<DiffLineIR>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ChartPointIR {
    pub x: f64,
    pub y: f64,
    pub label: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ChartSeriesIR {
    pub name: String,
    pub values: Vec<f64>,
    pub points: Vec<ChartPointIR>,
    pub color_slot: u8,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FootnoteEntryIR {
    pub id: String,
    pub label: String,
    pub url: Option<String>,
    pub text: String,
    pub children: Vec<RenderBlock>,
}

/// All 16 supported render block variants.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum BlockPayload {
    Paragraph {
        text: String,
        inlines: Vec<InlineSpanIR>,
    },
    Heading {
        level: u8,
        text: String,
        inlines: Vec<InlineSpanIR>,
        anchor_id: String,
    },
    List {
        ordered: bool,
        start: u32,
        items: Vec<ListItemIR>,
    },
    BlockQuote {
        children: Vec<RenderBlock>,
    },
    Callout {
        variant: CalloutVariant,
        title: Option<String>,
        children: Vec<RenderBlock>,
    },
    ThematicBreak,
    CodeBlock {
        lang: String,
        meta: String,
        code: String,
        line_count: u32,
        closed: bool,
        /// Flat zero-copy UTF-16 triples: `[u16_start, u16_end, slot_id, ...]`.
        highlights: Vec<u32>,
    },
    DiffBlock {
        file_path: Option<String>,
        hunks: Vec<DiffHunkIR>,
        raw_source: String,
        additions: u32,
        deletions: u32,
        closed: bool,
    },
    MathBlock {
        latex: String,
        closed: bool,
    },
    TableBlock {
        alignments: Vec<TableAlignment>,
        headers: Vec<TableCellIR>,
        rows: Vec<Vec<TableCellIR>>,
        col_count: u32,
    },
    MediaBlock {
        kind: MediaKind,
        src: String,
        alt: String,
        title: Option<String>,
    },
    DiagramBlock {
        engine: DiagramEngine,
        diagram_type: String,
        source: String,
        view_box: Option<String>,
        valid: bool,
        error_hint: Option<String>,
        closed: bool,
    },
    ChartBlock {
        chart_type: ChartType,
        title: Option<String>,
        x_label: Option<String>,
        y_label: Option<String>,
        categories: Vec<String>,
        series: Vec<ChartSeriesIR>,
        valid: bool,
        error_hint: Option<String>,
        raw_source: String,
        closed: bool,
    },
    DetailsBlock {
        summary: String,
        default_open: bool,
        children: Vec<RenderBlock>,
        closed: bool,
    },
    FootnoteList {
        entries: Vec<FootnoteEntryIR>,
    },
    WidgetBlock {
        widget_type: String,
        props_json: String,
        fallback_text: String,
        valid: bool,
        error_hint: Option<String>,
        closed: bool,
    },
}
