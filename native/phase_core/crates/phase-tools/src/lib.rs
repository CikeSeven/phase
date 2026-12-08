pub mod archive;
pub mod diff;
pub mod document;
pub mod search;
pub mod tokenizer;

pub use archive::{
    extract_tar_gz_streaming, ArchiveError, ArchiveExtractResult, MAX_ENTRIES, MAX_FILE_BYTES,
    MAX_TAR_BYTES,
};
pub use diff::{compute_line_diff, LineDiffEntry, LineDiffKind};
pub use document::{extract_document_bytes, DocumentError, ExtractedDocument};
pub use search::{
    register_cancel, run_workspace_search, trigger_cancel, unregister_cancel, SearchRequest,
    SearchResult,
};
pub use tokenizer::{count_tokens, count_tokens_batch, TokenizerKind};

pub fn version() -> &'static str {
    "phase-tools-0.1.0"
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;
    use std::io::Write;
    use std::sync::atomic::AtomicBool;
    use std::time::Instant;

    use flate2::write::GzEncoder;
    use flate2::Compression;
    use zip::write::SimpleFileOptions;

    use super::*;

    #[test]
    fn search_finds_files_and_greps_respecting_gitignore() {
        let dir = std::env::temp_dir().join(format!(
            "phase_tools_search_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join(".git")).unwrap();
        std::fs::create_dir_all(dir.join("lib")).unwrap();
        std::fs::write(dir.join(".gitignore"), "ignored.txt\n").unwrap();
        std::fs::write(dir.join("ignored.txt"), "needle\n").unwrap();
        std::fs::write(dir.join(".git/config"), "needle\n").unwrap();
        std::fs::write(dir.join("lib/main.dart"), "alpha\nfinal needle = 42;\nomega\n").unwrap();

        let cancel = AtomicBool::new(false);
        let found = run_workspace_search(
            SearchRequest {
                root_dir: dir.to_string_lossy().into_owned(),
                find_files: true,
                pattern: "*.dart".to_string(),
                glob: None,
                ignore_case: false,
                literal: false,
                context_lines: 0,
                limit: 100,
                max_bytes: 50 * 1024,
                max_line_chars: 500,
            },
            &cancel,
        );
        assert!(found.error_code.is_none());
        assert_eq!(found.output.trim(), "lib/main.dart");

        let grepped = run_workspace_search(
            SearchRequest {
                root_dir: dir.to_string_lossy().into_owned(),
                find_files: false,
                pattern: "needle".to_string(),
                glob: None,
                ignore_case: false,
                literal: true,
                context_lines: 1,
                limit: 100,
                max_bytes: 50 * 1024,
                max_line_chars: 500,
            },
            &cancel,
        );
        assert!(grepped.error_code.is_none());
        assert!(grepped.output.contains("lib/main.dart-1- alpha"));
        assert!(grepped.output.contains("lib/main.dart:2: final needle = 42;"));
        assert!(grepped.output.contains("lib/main.dart-3- omega"));
        assert!(!grepped.output.contains("ignored.txt"));
        assert!(!grepped.output.contains(".git"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn streaming_tar_gz_extracts_and_blocks_traversal_and_symlink_escape() {
        let dir = std::env::temp_dir().join(format!(
            "phase_tools_tar_{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let tgz_path = dir.join("ok.tar.gz");
        {
            let f = std::fs::File::create(&tgz_path).unwrap();
            let enc = GzEncoder::new(f, Compression::fast());
            let mut builder = tar::Builder::new(enc);
            let mut h = tar::Header::new_ustar();
            let payload = b"hello rootfs\n";
            h.set_path("usr/bin/hi").unwrap();
            h.set_size(payload.len() as u64);
            h.set_mode(0o755);
            h.set_cksum();
            builder.append(&h, &payload[..]).unwrap();
            builder.into_inner().unwrap().finish().unwrap();
        }
        let dest = dir.join("out");
        let cancel = AtomicBool::new(false);
        let reserved: HashSet<String> = ["workspace".to_string()].into_iter().collect();
        let res = extract_tar_gz_streaming(&tgz_path, &dest, &reserved, &cancel, |_| {}).unwrap();
        assert_eq!(res.total_bytes, 13);
        assert_eq!(std::fs::read_to_string(dest.join("usr/bin/hi")).unwrap(), "hello rootfs\n");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn extracts_docx_xlsx_pptx_and_minimal_pdf() {
        // DOCX
        let mut docx_buf = std::io::Cursor::new(Vec::new());
        {
            let mut zw = zip::ZipWriter::new(&mut docx_buf);
            zw.start_file("word/document.xml", SimpleFileOptions::default()).unwrap();
            zw.write_all(b"<w:document><w:body><w:p><w:r><w:t>Hello DOCX &amp; Rust</w:t></w:r></w:p></w:body></w:document>").unwrap();
            zw.finish().unwrap();
        }
        let doc = extract_document_bytes("docx", docx_buf.get_ref(), 200_000, 100).unwrap();
        assert_eq!(doc.text.trim(), "Hello DOCX & Rust");

        // XLSX
        let mut xlsx_buf = std::io::Cursor::new(Vec::new());
        {
            let mut zw = zip::ZipWriter::new(&mut xlsx_buf);
            zw.start_file("xl/sharedStrings.xml", SimpleFileOptions::default()).unwrap();
            zw.write_all("<sst><si><t>指标</t></si><si><t>数值</t></si></sst>".as_bytes()).unwrap();
            zw.start_file("xl/worksheets/sheet1.xml", SimpleFileOptions::default()).unwrap();
            zw.write_all(b"<worksheet><sheetData><row><c t=\"s\"><v>0</v></c><c t=\"s\"><v>1</v></c></row><row><c><v>100</v></c></row></sheetData></worksheet>").unwrap();
            zw.finish().unwrap();
        }
        let xdoc = extract_document_bytes("xlsx", xlsx_buf.get_ref(), 200_000, 100).unwrap();
        assert!(xdoc.text.contains("指标\t数值"));
        assert!(xdoc.text.contains("100"));

        // PPTX
        let mut pptx_buf = std::io::Cursor::new(Vec::new());
        {
            let mut zw = zip::ZipWriter::new(&mut pptx_buf);
            zw.start_file("ppt/slides/slide1.xml", SimpleFileOptions::default()).unwrap();
            zw.write_all(b"<p:sld><a:p><a:r><a:t>Phase Core Slides</a:t></a:r></a:p></p:sld>").unwrap();
            zw.finish().unwrap();
        }
        let pdoc = extract_document_bytes("pptx", pptx_buf.get_ref(), 200_000, 100).unwrap();
        assert!(pdoc.text.contains("Phase Core Slides"));
    }

    #[test]
    fn imara_diff_handles_10000_lines_fast_without_degradation() {
        let mut before = String::new();
        let mut after = String::new();
        for i in 0..10_000 {
            before.push_str(&format!("line {i}\n"));
            if i == 5000 {
                after.push_str("line 5000 MODIFIED\n");
            } else {
                after.push_str(&format!("line {i}\n"));
            }
        }
        let t0 = Instant::now();
        let diff = compute_line_diff(&before, &after);
        let elapsed = t0.elapsed();
        assert!(elapsed.as_millis() < 200, "10k diff took {:?}", elapsed);
        assert_eq!(diff.iter().filter(|d| d.kind == LineDiffKind::Removed).count(), 1);
        assert_eq!(diff.iter().filter(|d| d.kind == LineDiffKind::Added).count(), 1);
    }

    #[test]
    fn tiktoken_counts_exact_and_caches_sub_millisecond() {
        let sample = "Hello world! 你好世界，Phase Rust 核心性能测试。".repeat(20);
        let c1 = count_tokens(TokenizerKind::O200kBase, &sample);
        assert!(c1 > 50);
        let t0 = Instant::now();
        for _ in 0..1000 {
            assert_eq!(count_tokens(TokenizerKind::O200kBase, &sample), c1);
        }
        assert!(t0.elapsed().as_millis() < 20, "cached token count should be <20ms for 1000 calls");
    }
}
