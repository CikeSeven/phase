use std::collections::HashMap;
use std::io::{Cursor, Read};

use quick_xml::events::Event;
use quick_xml::Reader;
use zip::ZipArchive;

const MAX_ZIP_ENTRIES: usize = 2000;
const MAX_ZIP_ENTRY_BYTES: u64 = 25 * 1024 * 1024;
const MAX_ZIP_TOTAL_BYTES: u64 = 50 * 1024 * 1024;
const MAX_ZIP_RATIO: u64 = 100;

#[derive(Debug, Clone)]
pub struct ExtractedDocument {
    pub text: String,
    pub truncated: bool,
    pub page_count: u32,
}

#[derive(Debug, Clone)]
pub struct DocumentError {
    pub code: String,
    pub message: String,
}

impl DocumentError {
    fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.to_string(),
            message: message.into(),
        }
    }
}

/// Extracts plain text from PDF, DOCX, XLSX, PPTX, or EPUB bytes natively in Rust
/// with strict zip-bomb caps and character truncation limits.
pub fn extract_document_bytes(
    extension: &str,
    bytes: &[u8],
    max_characters: usize,
    max_pdf_pages: usize,
) -> Result<ExtractedDocument, DocumentError> {
    let ext = extension.trim().trim_start_matches('.').to_ascii_lowercase();
    let (raw_text, page_count) = match ext.as_str() {
        "pdf" => extract_pdf(bytes, max_pdf_pages)?,
        "docx" => (extract_docx(bytes)?, 0),
        "xlsx" => (extract_xlsx(bytes)?, 0),
        "pptx" => (extract_pptx(bytes)?, 0),
        "epub" => (extract_epub(bytes)?, 0),
        other => {
            return Err(DocumentError::new(
                "unsupported",
                format!("暂不支持的文件类型：{other}"),
            ));
        }
    };

    if raw_text.trim().is_empty() {
        return Err(DocumentError::new(
            "empty",
            "没有可提取的文字（扫描件需要 OCR）",
        ));
    }

    let char_count = raw_text.chars().count();
    if char_count > max_characters {
        let clipped: String = raw_text.chars().take(max_characters).collect();
        Ok(ExtractedDocument {
            text: clipped,
            truncated: true,
            page_count,
        })
    } else {
        Ok(ExtractedDocument {
            text: raw_text,
            truncated: false,
            page_count,
        })
    }
}

fn extract_pdf(bytes: &[u8], max_pages: usize) -> Result<(String, u32), DocumentError> {
    let doc = lopdf::Document::load_mem(bytes)
        .map_err(|e| DocumentError::new("parseError", format!("PDF 解析失败：{}", brief(&e))))?;
    let pages = doc.get_pages();
    let page_count = pages.len();
    if max_pages > 0 && page_count > max_pages {
        return Err(DocumentError::new(
            "tooManyPages",
            format!("PDF 超过 {max_pages} 页，请读取较小的文档"),
        ));
    }

    let mut page_nums: Vec<u32> = pages.keys().copied().collect();
    page_nums.sort_unstable();
    let mut out = String::new();
    for (idx, pnum) in page_nums.into_iter().enumerate() {
        if idx > 0 && !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        let page_text = doc.extract_text(&[pnum]).unwrap_or_default();
        if !page_text.trim().is_empty() {
            out.push_str(&page_text);
        } else if let Some(&obj_id) = pages.get(&pnum) {
            // Fallback raw content-stream text scanner for minimal/custom PDFs without font encoding dicts.
            if let Ok(content_bytes) = doc.get_page_content(obj_id) {
                let fallback = scan_raw_pdf_text_operators(&content_bytes);
                if !fallback.trim().is_empty() {
                    out.push_str(&fallback);
                }
            }
        }
    }
    Ok((out, page_count as u32))
}

/// Lightweight fallback scanner for `Tj` / `TJ` literal strings in simple PDF content streams.
fn scan_raw_pdf_text_operators(stream: &[u8]) -> String {
    let mut out = String::new();
    let mut i = 0usize;
    while i < stream.len() {
        if stream[i] == b'(' {
            i += 1;
            let mut depth = 1usize;
            let mut chunk = Vec::new();
            while i < stream.len() && depth > 0 {
                let b = stream[i];
                if b == b'\\' && i + 1 < stream.len() {
                    i += 1;
                    match stream[i] {
                        b'n' => chunk.push(b'\n'),
                        b'r' => chunk.push(b'\r'),
                        b't' => chunk.push(b'\t'),
                        other => chunk.push(other),
                    }
                } else if b == b'(' {
                    depth += 1;
                    chunk.push(b);
                } else if b == b')' {
                    depth -= 1;
                    if depth > 0 {
                        chunk.push(b);
                    }
                } else {
                    chunk.push(b);
                }
                i += 1;
            }
            if !chunk.is_empty() {
                if let Ok(s) = std::str::from_utf8(&chunk) {
                    out.push_str(s);
                } else {
                    out.push_str(&String::from_utf8_lossy(&chunk));
                }
            }
            continue;
        }
        i += 1;
    }
    out
}

fn open_safe_zip(bytes: &[u8]) -> Result<ZipArchive<Cursor<&[u8]>>, DocumentError> {
    let archive = ZipArchive::new(Cursor::new(bytes))
        .map_err(|e| DocumentError::new("parseError", format!("压缩文档解析失败：{}", brief(&e))))?;
    if archive.len() > MAX_ZIP_ENTRIES {
        return Err(DocumentError::new("zipBomb", "压缩文档条目数量超出安全上限"));
    }
    Ok(archive)
}

fn read_zip_entry_safe(
    archive: &mut ZipArchive<Cursor<&[u8]>>,
    name: &str,
    total_read: &mut u64,
) -> Result<String, DocumentError> {
    let mut file = archive
        .by_name(name)
        .map_err(|_| DocumentError::new("missingEntry", format!("缺少必要文档内容：{name}")))?;
    let comp = file.compressed_size().max(1);
    let declared = file.size();
    if declared > MAX_ZIP_ENTRY_BYTES || *total_read + declared > MAX_ZIP_TOTAL_BYTES {
        return Err(DocumentError::new("zipBomb", "文档解压体积超出安全上限"));
    }
    if declared > 4 * 1024 * 1024 && declared / comp > MAX_ZIP_RATIO {
        return Err(DocumentError::new("zipBomb", "检测到异常压缩比，已中止解压"));
    }

    let mut buf = Vec::with_capacity((declared as usize).min(256 * 1024));
    let mut chunk = [0u8; 16 * 1024];
    loop {
        let n = file
            .read(&mut chunk)
            .map_err(|e| DocumentError::new("parseError", format!("读取压缩条目失败：{}", brief(&e))))?;
        if n == 0 {
            break;
        }
        *total_read += n as u64;
        if buf.len() as u64 + n as u64 > MAX_ZIP_ENTRY_BYTES || *total_read > MAX_ZIP_TOTAL_BYTES {
            return Err(DocumentError::new("zipBomb", "文档解压体积超出安全上限"));
        }
        buf.extend_from_slice(&chunk[..n]);
    }
    Ok(String::from_utf8_lossy(&buf).into_owned())
}

fn extract_docx(bytes: &[u8]) -> Result<String, DocumentError> {
    let mut archive = open_safe_zip(bytes)?;
    let mut total = 0u64;
    let xml = read_zip_entry_safe(&mut archive, "word/document.xml", &mut total)
        .map_err(|e| {
            if e.code == "missingEntry" {
                DocumentError::new("parseError", "不是有效的 DOCX：缺少 word/document.xml")
            } else {
                e
            }
        })?;

    let mut reader = Reader::from_str(&xml);
    reader.config_mut().trim_text(false);
    let mut out = String::new();
    let mut in_text = false;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let name = e.name();
                match name.as_ref() {
                    b"w:t" | b"t" => in_text = true,
                    b"w:tab" => out.push('\t'),
                    b"w:br" => out.push('\n'),
                    _ => {}
                }
            }
            Ok(Event::Empty(e)) => match e.name().as_ref() {
                b"w:tab" => out.push('\t'),
                b"w:br" => out.push('\n'),
                _ => {}
            },
            Ok(Event::Text(t)) if in_text => {
                if let Ok(unesc) = t.unescape() {
                    out.push_str(&unesc);
                }
            }
            Ok(Event::End(e)) => match e.name().as_ref() {
                b"w:t" | b"t" => in_text = false,
                b"w:p" => out.push('\n'),
                _ => {}
            },
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(DocumentError::new(
                    "parseError",
                    format!("DOCX 解析失败：{}", brief(&e)),
                ));
            }
            _ => {}
        }
    }
    Ok(out)
}

fn extract_xlsx(bytes: &[u8]) -> Result<String, DocumentError> {
    let mut archive = open_safe_zip(bytes)?;
    let mut total = 0u64;

    // 1. Parse optional sharedStrings.xml
    let mut shared_strings: Vec<String> = Vec::new();
    if let Ok(ss_xml) = read_zip_entry_safe(&mut archive, "xl/sharedStrings.xml", &mut total) {
        let mut reader = Reader::from_str(&ss_xml);
        let mut in_si = false;
        let mut in_t = false;
        let mut current = String::new();
        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => match e.name().as_ref() {
                    b"si" => {
                        in_si = true;
                        current.clear();
                    }
                    b"t" if in_si => in_t = true,
                    _ => {}
                },
                Ok(Event::Text(t)) if in_t => {
                    if let Ok(u) = t.unescape() {
                        current.push_str(&u);
                    }
                }
                Ok(Event::End(e)) => match e.name().as_ref() {
                    b"t" => in_t = false,
                    b"si" => {
                        in_si = false;
                        shared_strings.push(std::mem::take(&mut current));
                    }
                    _ => {}
                },
                Ok(Event::Eof) => break,
                Err(_) => break,
                _ => {}
            }
        }
    }

    // 2. Collect worksheet XML paths sorted numerically
    let mut sheets: Vec<(u32, String)> = Vec::new();
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            let name = entry.name().to_string();
            if let Some(rest) = name
                .strip_prefix("xl/worksheets/sheet")
                .and_then(|s| s.strip_suffix(".xml"))
            {
                let idx = rest.parse::<u32>().unwrap_or(u32::MAX);
                sheets.push((idx, name));
            }
        }
    }
    sheets.sort_by_key(|(idx, _)| *idx);
    if sheets.is_empty() {
        return Err(DocumentError::new(
            "parseError",
            "不是有效的 XLSX：缺少工作表数据",
        ));
    }

    let mut out = String::new();
    for (sheet_pos, (_, sheet_path)) in sheets.into_iter().enumerate() {
        let xml = read_zip_entry_safe(&mut archive, &sheet_path, &mut total)?;
        if sheet_pos > 0 && !out.is_empty() {
            out.push('\n');
        }
        let mut reader = Reader::from_str(&xml);
        let mut cell_type = String::new();
        let mut in_v = false;
        let mut in_t = false;
        let mut cell_val = String::new();
        let mut row_cells: Vec<String> = Vec::new();
        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => match e.name().as_ref() {
                    b"row" => row_cells.clear(),
                    b"c" => {
                        cell_type.clear();
                        cell_val.clear();
                        for attr in e.attributes().flatten() {
                            if attr.key.as_ref() == b"t" {
                                cell_type = String::from_utf8_lossy(&attr.value).into_owned();
                            }
                        }
                    }
                    b"v" => in_v = true,
                    b"t" => in_t = true,
                    _ => {}
                },
                Ok(Event::Text(t)) if in_v || in_t => {
                    if let Ok(u) = t.unescape() {
                        cell_val.push_str(&u);
                    }
                }
                Ok(Event::End(e)) => match e.name().as_ref() {
                    b"v" => in_v = false,
                    b"t" => in_t = false,
                    b"c" => {
                        let resolved = if cell_type == "s" {
                            cell_val
                                .trim()
                                .parse::<usize>()
                                .ok()
                                .and_then(|idx| shared_strings.get(idx))
                                .cloned()
                                .unwrap_or_default()
                        } else {
                            cell_val.clone()
                        };
                        if !resolved.is_empty() {
                            row_cells.push(resolved);
                        }
                    }
                    b"row" => {
                        if !row_cells.is_empty() {
                            out.push_str(&row_cells.join("\t"));
                            out.push('\n');
                        }
                    }
                    _ => {}
                },
                Ok(Event::Eof) => break,
                Err(_) => break,
                _ => {}
            }
        }
    }
    Ok(out)
}

fn extract_pptx(bytes: &[u8]) -> Result<String, DocumentError> {
    let mut archive = open_safe_zip(bytes)?;
    let mut total = 0u64;
    let mut slides: Vec<(u32, String)> = Vec::new();
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            let name = entry.name().to_string();
            if let Some(rest) = name
                .strip_prefix("ppt/slides/slide")
                .and_then(|s| s.strip_suffix(".xml"))
            {
                let idx = rest.parse::<u32>().unwrap_or(u32::MAX);
                slides.push((idx, name));
            }
        }
    }
    slides.sort_by_key(|(idx, _)| *idx);
    if slides.is_empty() {
        return Err(DocumentError::new(
            "parseError",
            "不是有效的 PPTX：缺少幻灯片内容",
        ));
    }

    let mut out = String::new();
    for (num, path) in slides {
        let xml = read_zip_entry_safe(&mut archive, &path, &mut total)?;
        let mut slide_text = String::new();
        let mut reader = Reader::from_str(&xml);
        let mut in_at = false;
        loop {
            match reader.read_event() {
                Ok(Event::Start(e)) => {
                    if e.name().as_ref() == b"a:t" {
                        in_at = true;
                    }
                }
                Ok(Event::Text(t)) if in_at => {
                    if let Ok(u) = t.unescape() {
                        slide_text.push_str(&u);
                    }
                }
                Ok(Event::End(e)) => match e.name().as_ref() {
                    b"a:t" => in_at = false,
                    b"a:p" => slide_text.push('\n'),
                    _ => {}
                },
                Ok(Event::Eof) => break,
                Err(_) => break,
                _ => {}
            }
        }
        if !slide_text.trim().is_empty() {
            if !out.is_empty() {
                out.push('\n');
            }
            out.push_str(&format!("--- Slide {num} ---\n"));
            out.push_str(slide_text.trim());
            out.push('\n');
        }
    }
    Ok(out)
}

fn extract_epub(bytes: &[u8]) -> Result<String, DocumentError> {
    let mut archive = open_safe_zip(bytes)?;
    let mut total = 0u64;
    let container_xml = read_zip_entry_safe(&mut archive, "META-INF/container.xml", &mut total)
        .map_err(|_| DocumentError::new("parseError", "不是有效的 EPUB：缺少 container.xml"))?;

    let mut opf_path = String::new();
    let mut reader = Reader::from_str(&container_xml);
    loop {
        match reader.read_event() {
            Ok(Event::Empty(e)) | Ok(Event::Start(e)) => {
                if e.name().as_ref().ends_with(b"rootfile") {
                    for attr in e.attributes().flatten() {
                        if attr.key.as_ref() == b"full-path" {
                            opf_path = String::from_utf8_lossy(&attr.value).into_owned();
                            break;
                        }
                    }
                }
            }
            Ok(Event::Eof) => break,
            Err(_) => break,
            _ => {}
        }
    }
    if opf_path.is_empty() {
        return Err(DocumentError::new("parseError", "EPUB 缺少 OPF 目录入口"));
    }

    let opf_dir = opf_path
        .rfind('/')
        .map(|i| &opf_path[..=i])
        .unwrap_or("");
    let opf_xml = read_zip_entry_safe(&mut archive, &opf_path, &mut total)?;
    let mut manifest: HashMap<String, String> = HashMap::new();
    let mut spine: Vec<String> = Vec::new();
    let mut opf_reader = Reader::from_str(&opf_xml);
    loop {
        match opf_reader.read_event() {
            Ok(Event::Empty(e)) | Ok(Event::Start(e)) => match e.name().as_ref() {
                b"item" => {
                    let mut id = String::new();
                    let mut href = String::new();
                    for attr in e.attributes().flatten() {
                        match attr.key.as_ref() {
                            b"id" => id = String::from_utf8_lossy(&attr.value).into_owned(),
                            b"href" => href = String::from_utf8_lossy(&attr.value).into_owned(),
                            _ => {}
                        }
                    }
                    if !id.is_empty() && !href.is_empty() {
                        manifest.insert(id, href);
                    }
                }
                b"itemref" => {
                    for attr in e.attributes().flatten() {
                        if attr.key.as_ref() == b"idref" {
                            spine.push(String::from_utf8_lossy(&attr.value).into_owned());
                        }
                    }
                }
                _ => {}
            },
            Ok(Event::Eof) => break,
            Err(_) => break,
            _ => {}
        }
    }

    let mut out = String::new();
    for idref in spine {
        let Some(href) = manifest.get(&idref) else {
            continue;
        };
        let full_path = format!("{opf_dir}{href}");
        let Ok(xhtml) = read_zip_entry_safe(&mut archive, &full_path, &mut total) else {
            continue;
        };
        let chapter = strip_xhtml_to_text(&xhtml);
        if !chapter.trim().is_empty() {
            if !out.is_empty() {
                out.push_str("\n\n");
            }
            out.push_str(chapter.trim());
        }
    }
    Ok(out)
}

fn strip_xhtml_to_text(xhtml: &str) -> String {
    let mut reader = Reader::from_str(xhtml);
    let mut out = String::new();
    let mut skip_depth = 0usize;
    loop {
        match reader.read_event() {
            Ok(Event::Start(e)) => {
                let tag = e.name();
                if matches!(tag.as_ref(), b"script" | b"style" | b"head") {
                    skip_depth += 1;
                }
            }
            Ok(Event::End(e)) => {
                let tag = e.name();
                if matches!(tag.as_ref(), b"script" | b"style" | b"head") {
                    skip_depth = skip_depth.saturating_sub(1);
                } else if skip_depth == 0
                    && matches!(
                        tag.as_ref(),
                        b"p" | b"div" | b"li" | b"h1" | b"h2" | b"h3" | b"h4" | b"tr"
                    )
                {
                    out.push('\n');
                }
            }
            Ok(Event::Empty(e)) if skip_depth == 0 && e.name().as_ref() == b"br" => {
                out.push('\n');
            }
            Ok(Event::Text(t)) if skip_depth == 0 => {
                if let Ok(u) = t.unescape() {
                    out.push_str(&u);
                }
            }
            Ok(Event::Eof) => break,
            Err(_) => break,
            _ => {}
        }
    }
    out
}

fn brief(err: &dyn std::fmt::Display) -> String {
    let s = err.to_string();
    if s.chars().count() > 120 {
        let clipped: String = s.chars().take(120).collect();
        format!("{clipped}…")
    } else {
        s
    }
}
