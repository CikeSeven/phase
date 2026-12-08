use std::collections::{BTreeMap, HashSet};
use std::fs::{self, File};
use std::io::{self, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use flate2::read::GzDecoder;

pub const MAX_TAR_BYTES: u64 = 256 * 1024 * 1024;
pub const MAX_FILE_BYTES: u64 = 64 * 1024 * 1024;
pub const MAX_ENTRIES: usize = 20_000;
const MAX_PAX_BYTES: u64 = 65_536;

#[derive(Debug, Clone)]
pub struct ArchiveExtractResult {
    pub total_bytes: u64,
    pub mode_paths: Vec<String>,
    pub mode_values: Vec<u32>,
}

#[derive(Debug, Clone)]
pub struct ArchiveError {
    pub code: String,
    pub message: String,
}

impl ArchiveError {
    fn new(code: &str, message: &str) -> Self {
        Self {
            code: code.to_string(),
            message: message.to_string(),
        }
    }
}

struct CountingReader<R> {
    inner: R,
    read_bytes: u64,
    limit: u64,
}

impl<R: Read> Read for CountingReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.read_bytes = self.read_bytes.saturating_add(n as u64);
        if self.read_bytes > self.limit {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "archiveLimit:inflated",
            ));
        }
        Ok(n)
    }
}

/// Single-pass streaming `.tar.gz` extractor requiring ZERO intermediate `.tar` file on disk
/// while enforcing every security invariant of `RootfsArchive`:
/// - 256 MiB inflated & extracted byte cap, 64 MiB per-file cap, 20,000 entry cap
/// - Raw 512-byte tar header checksum verification
/// - PAX `path` / `linkpath` support; strict rejection of `size` and `GNU.sparse*`
/// - Path traversal / backslash / NUL / reserved root name / duplicate entry rejection
/// - Deferred link creation: rejects any entry beneath a symlink/hardlink; copies hardlinks
///   within total budget; rewrites absolute symlinks to contained relative paths.
pub fn extract_tar_gz_streaming<P>(
    archive_path: &Path,
    dest_dir: &Path,
    reserved_root_names: &HashSet<String>,
    cancel: &AtomicBool,
    mut on_progress: P,
) -> Result<ArchiveExtractResult, ArchiveError>
where
    P: FnMut(u64),
{
    if cancel.load(Ordering::Relaxed) {
        return Err(ArchiveError::new("cancelled", "解压已取消"));
    }

    let file = File::open(archive_path)
        .map_err(|_| ArchiveError::new("archiveInvalid", "无法打开环境归档文件"))?;
    let gz = GzDecoder::new(BufReader::with_capacity(64 * 1024, file));
    let mut reader = CountingReader {
        inner: gz,
        read_bytes: 0,
        limit: MAX_TAR_BYTES,
    };

    fs::create_dir_all(dest_dir)
        .map_err(|_| ArchiveError::new("archiveInvalid", "无法创建目标解压目录"))?;

    let mut links: BTreeMap<String, (String, bool)> = BTreeMap::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut modes: BTreeMap<String, u32> = BTreeMap::new();
    let mut total: u64 = 0;
    let mut headers: usize = 0;
    let mut next_name: Option<String> = None;
    let mut next_link: Option<String> = None;
    let mut header = [0u8; 512];
    let mut copy_buf = vec![0u8; 64 * 1024];

    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(ArchiveError::new("cancelled", "解压已取消"));
        }
        match read_exact_or_eof(&mut reader, &mut header)? {
            ReadHeaderOutcome::Eof => break,
            ReadHeaderOutcome::Incomplete => {
                return Err(ArchiveError::new("archiveInvalid", "环境归档不完整"));
            }
            ReadHeaderOutcome::Ok => {}
        }
        if header.iter().all(|&b| b == 0) {
            break;
        }
        verify_tar_checksum(&header)?;

        headers += 1;
        if headers > MAX_ENTRIES * 2 {
            return Err(ArchiveError::new("archiveLimit", "环境归档条目超过上限"));
        }

        let type_flag = header[156];
        let file_size = parse_tar_octal(&header[124..136])
            .ok_or_else(|| ArchiveError::new("archiveInvalid", "环境归档大小字段损坏"))?;
        let mode = parse_tar_octal(&header[100..108]).unwrap_or(0o644) as u32;
        let raw_name = extract_tar_name(&header);
        let raw_link = extract_cstr(&header[157..257]);
        let padding = ((512 - (file_size % 512)) % 512) as usize;

        if type_flag == b'x' || type_flag == b'g' {
            if file_size > MAX_PAX_BYTES {
                return Err(ArchiveError::new("archiveLimit", "环境归档元数据超过上限"));
            }
            let mut pax_bytes = vec![0u8; file_size as usize];
            read_exact_checked(&mut reader, &mut pax_bytes)?;
            skip_padding(&mut reader, padding)?;
            parse_pax(&pax_bytes, &mut next_name, &mut next_link)?;
            continue;
        }

        let raw_effective = next_name.take().unwrap_or(raw_name);
        let linked_effective = next_link.take().unwrap_or(raw_link);
        let name = normalize_relative_posix(&raw_effective)?;

        if name == "." {
            skip_bytes(&mut reader, file_size, &mut copy_buf, cancel)?;
            skip_padding(&mut reader, padding)?;
            continue;
        }
        let first_seg = name.split('/').next().unwrap_or("");
        if reserved_root_names.contains(first_seg) {
            return Err(ArchiveError::new(
                "archivePath",
                "环境镜像不能覆盖工作区或服务目录",
            ));
        }
        if !seen.insert(name.clone()) || seen.len() > MAX_ENTRIES || file_size > MAX_FILE_BYTES {
            return Err(ArchiveError::new(
                "archiveLimit",
                "环境归档包含重名条目或超出上限",
            ));
        }

        let target_path = dest_dir.join(&name);
        match type_flag {
            b'5' => {
                // Directory
                fs::create_dir_all(&target_path)
                    .map_err(|_| ArchiveError::new("archiveInvalid", "创建目录失败"))?;
                skip_bytes(&mut reader, file_size, &mut copy_buf, cancel)?;
                skip_padding(&mut reader, padding)?;
                modes.insert(target_path.to_string_lossy().into_owned(), mode & 0o777);
            }
            b'1' | b'2' => {
                // Hardlink ('1') or Symlink ('2')
                skip_bytes(&mut reader, file_size, &mut copy_buf, cancel)?;
                skip_padding(&mut reader, padding)?;
                let hard = type_flag == b'1';
                let joined = if let Some(stripped) = linked_effective.strip_prefix('/') {
                    stripped.to_string()
                } else if hard {
                    linked_effective
                } else {
                    posix_join(posix_dirname(&name), &linked_effective)
                };
                let resolved = normalize_relative_posix(&joined)?;
                links.insert(name.clone(), (resolved, hard));
            }
            b'0' | 0 => {
                // Regular file
                total = total.saturating_add(file_size);
                if total > MAX_TAR_BYTES {
                    return Err(ArchiveError::new("archiveLimit", "环境文件总量超过上限"));
                }
                if let Some(parent) = target_path.parent() {
                    fs::create_dir_all(parent)
                        .map_err(|_| ArchiveError::new("archiveInvalid", "创建父目录失败"))?;
                }
                let mut out = File::create(&target_path)
                    .map_err(|_| ArchiveError::new("archiveInvalid", "写入目标文件失败"))?;
                let mut remaining = file_size;
                while remaining > 0 {
                    if cancel.load(Ordering::Relaxed) {
                        return Err(ArchiveError::new("cancelled", "解压已取消"));
                    }
                    let want = (remaining as usize).min(copy_buf.len());
                    read_exact_checked(&mut reader, &mut copy_buf[..want])?;
                    out.write_all(&copy_buf[..want])
                        .map_err(|_| ArchiveError::new("archiveInvalid", "写入文件内容失败"))?;
                    remaining -= want as u64;
                }
                skip_padding(&mut reader, padding)?;
                modes.insert(target_path.to_string_lossy().into_owned(), mode & 0o777);
            }
            _ => {
                return Err(ArchiveError::new("archiveType", "环境归档包含不支持的条目类型"));
            }
        }

        if seen.len() % 32 == 0 {
            on_progress(total);
        }
    }

    // Security check: no archive entry may reside beneath a symlink or hardlink.
    for name in &seen {
        let mut parent = posix_dirname(name);
        while parent != "." {
            if links.contains_key(parent) {
                return Err(ArchiveError::new("archiveLink", "环境归档试图通过链接写入文件"));
            }
            parent = posix_dirname(parent);
        }
    }

    // Materialize hardlinks as copies within MAX_TAR_BYTES.
    for (name, (resolved, hard)) in &links {
        if !*hard {
            continue;
        }
        if cancel.load(Ordering::Relaxed) {
            return Err(ArchiveError::new("cancelled", "解压已取消"));
        }
        if links.contains_key(resolved) {
            return Err(ArchiveError::new("archiveLink", "环境硬链接目标无效"));
        }
        let src = dest_dir.join(resolved);
        let src_meta = fs::metadata(&src)
            .map_err(|_| ArchiveError::new("archiveLink", "环境硬链接目标不存在"))?;
        let dst = dest_dir.join(name);
        if let Some(parent) = dst.parent() {
            fs::create_dir_all(parent)
                .map_err(|_| ArchiveError::new("archiveInvalid", "创建硬链接父目录失败"))?;
        }
        fs::copy(&src, &dst)
            .map_err(|_| ArchiveError::new("archiveLink", "复制硬链接文件失败"))?;
        total = total.saturating_add(src_meta.len());
        if total > MAX_TAR_BYTES {
            return Err(ArchiveError::new("archiveLimit", "环境文件总量超过上限"));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let m = modes
                .get(&src.to_string_lossy().into_owned())
                .copied()
                .unwrap_or_else(|| src_meta.permissions().mode() & 0o777);
            modes.insert(dst.to_string_lossy().into_owned(), m);
        }
    }

    // Create relative symlinks last.
    for (name, (resolved, hard)) in &links {
        if *hard {
            continue;
        }
        if cancel.load(Ordering::Relaxed) {
            return Err(ArchiveError::new("cancelled", "解压已取消"));
        }
        let dst = dest_dir.join(name);
        if let Some(parent) = dst.parent() {
            fs::create_dir_all(parent)
                .map_err(|_| ArchiveError::new("archiveInvalid", "创建符号链接父目录失败"))?;
        }
        let rel_target = posix_relative(resolved, posix_dirname(name));
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&rel_target, &dst)
                .map_err(|_| ArchiveError::new("archiveLink", "创建符号链接失败"))?;
        }
        #[cfg(not(unix))]
        {
            let _ = rel_target;
        }
    }

    on_progress(total);
    let mut mode_paths = Vec::with_capacity(modes.len());
    let mut mode_values = Vec::with_capacity(modes.len());
    for (p, m) in modes {
        mode_paths.push(p);
        mode_values.push(m);
    }

    Ok(ArchiveExtractResult {
        total_bytes: total,
        mode_paths,
        mode_values,
    })
}

enum ReadHeaderOutcome {
    Ok,
    Eof,
    Incomplete,
}

fn read_exact_or_eof<R: Read>(r: &mut R, buf: &mut [u8]) -> Result<ReadHeaderOutcome, ArchiveError> {
    let mut filled = 0usize;
    while filled < buf.len() {
        match r.read(&mut buf[filled..]) {
            Ok(0) => {
                return Ok(if filled == 0 {
                    ReadHeaderOutcome::Eof
                } else {
                    ReadHeaderOutcome::Incomplete
                });
            }
            Ok(n) => filled += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(map_io_err(e)),
        }
    }
    Ok(ReadHeaderOutcome::Ok)
}

fn read_exact_checked<R: Read>(r: &mut R, buf: &mut [u8]) -> Result<(), ArchiveError> {
    match read_exact_or_eof(r, buf)? {
        ReadHeaderOutcome::Ok => Ok(()),
        _ => Err(ArchiveError::new("archiveInvalid", "环境文件内容不完整")),
    }
}

fn skip_padding<R: Read>(r: &mut R, padding: usize) -> Result<(), ArchiveError> {
    if padding == 0 {
        return Ok(());
    }
    let mut pad = [0u8; 512];
    read_exact_checked(r, &mut pad[..padding])
}

fn skip_bytes<R: Read>(
    r: &mut R,
    mut remaining: u64,
    buf: &mut [u8],
    cancel: &AtomicBool,
) -> Result<(), ArchiveError> {
    while remaining > 0 {
        if cancel.load(Ordering::Relaxed) {
            return Err(ArchiveError::new("cancelled", "解压已取消"));
        }
        let want = (remaining as usize).min(buf.len());
        read_exact_checked(r, &mut buf[..want])?;
        remaining -= want as u64;
    }
    Ok(())
}

fn map_io_err(e: io::Error) -> ArchiveError {
    if e.to_string().contains("archiveLimit:inflated") {
        ArchiveError::new("archiveLimit", "环境解压体积超过上限")
    } else {
        ArchiveError::new("archiveInvalid", "环境归档解压失败")
    }
}

fn verify_tar_checksum(header: &[u8; 512]) -> Result<(), ArchiveError> {
    let expected = parse_tar_octal(&header[148..156])
        .ok_or_else(|| ArchiveError::new("archiveInvalid", "环境归档头校验失败"))?;
    let mut actual: u64 = 0;
    for (i, &b) in header.iter().enumerate() {
        actual += if (148..156).contains(&i) { 32 } else { b as u64 };
    }
    if actual != expected {
        return Err(ArchiveError::new("archiveInvalid", "环境归档头校验失败"));
    }
    Ok(())
}

fn parse_tar_octal(slice: &[u8]) -> Option<u64> {
    let text = String::from_utf8_lossy(slice);
    let trimmed = text.trim_matches(|c: char| c == '\0' || c.is_ascii_whitespace());
    if trimmed.is_empty() {
        return Some(0);
    }
    u64::from_str_radix(trimmed, 8).ok()
}

fn extract_cstr(slice: &[u8]) -> String {
    let end = slice.iter().position(|&b| b == 0).unwrap_or(slice.len());
    String::from_utf8_lossy(&slice[..end]).into_owned()
}

fn extract_tar_name(header: &[u8; 512]) -> String {
    let name = extract_cstr(&header[0..100]);
    let prefix = extract_cstr(&header[345..500]);
    if prefix.is_empty() {
        name
    } else {
        format!("{prefix}/{name}")
    }
}

fn parse_pax(
    bytes: &[u8],
    next_name: &mut Option<String>,
    next_link: &mut Option<String>,
) -> Result<(), ArchiveError> {
    let mut offset = 0usize;
    while offset < bytes.len() {
        let Some(rel_space) = bytes[offset..].iter().position(|&b| b == b' ') else {
            return Err(ArchiveError::new("archiveInvalid", "环境归档元数据损坏"));
        };
        let space = offset + rel_space;
        let len_str = std::str::from_utf8(&bytes[offset..space])
            .map_err(|_| ArchiveError::new("archiveInvalid", "环境归档元数据损坏"))?;
        let length: usize = len_str
            .parse()
            .map_err(|_| ArchiveError::new("archiveInvalid", "环境归档元数据损坏"))?;
        if length <= rel_space + 1
            || offset + length > bytes.len()
            || bytes[offset + length - 1] != b'\n'
        {
            return Err(ArchiveError::new("archiveInvalid", "环境归档元数据损坏"));
        }
        let text = std::str::from_utf8(&bytes[space + 1..offset + length - 1])
            .map_err(|_| ArchiveError::new("archiveInvalid", "环境归档元数据损坏"))?;
        let Some(eq) = text.find('=') else {
            return Err(ArchiveError::new("archiveInvalid", "环境归档元数据损坏"));
        };
        if eq < 1 {
            return Err(ArchiveError::new("archiveInvalid", "环境归档元数据损坏"));
        }
        let key = &text[..eq];
        let val = &text[eq + 1..];
        if key == "path" {
            *next_name = Some(val.to_string());
        } else if key == "linkpath" {
            *next_link = Some(val.to_string());
        } else if key == "size" || key.starts_with("GNU.sparse") {
            return Err(ArchiveError::new(
                "archiveType",
                "环境归档包含不支持的大小覆盖或稀疏文件",
            ));
        }
        offset += length;
    }
    Ok(())
}

fn normalize_relative_posix(value: &str) -> Result<String, ArchiveError> {
    if value.contains('\0') || value.contains('\\') || value.starts_with('/') || value.len() > 4096 {
        return Err(ArchiveError::new("archivePath", "环境归档路径越界"));
    }
    let mut segs: Vec<&str> = Vec::new();
    for part in value.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if segs.pop().is_none() {
                    return Err(ArchiveError::new("archivePath", "环境归档路径越界"));
                }
            }
            other => segs.push(other),
        }
    }
    if segs.is_empty() {
        Ok(".".to_string())
    } else {
        Ok(segs.join("/"))
    }
}

fn posix_dirname(path: &str) -> &str {
    match path.rfind('/') {
        Some(idx) if idx > 0 => &path[..idx],
        _ => ".",
    }
}

fn posix_join(base: &str, rel: &str) -> String {
    if base == "." || base.is_empty() {
        rel.to_string()
    } else {
        format!("{base}/{rel}")
    }
}

fn posix_relative(target: &str, from_dir: &str) -> String {
    let from_parts: Vec<&str> = if from_dir == "." || from_dir.is_empty() {
        Vec::new()
    } else {
        from_dir.split('/').filter(|s| !s.is_empty()).collect()
    };
    let to_parts: Vec<&str> = if target == "." || target.is_empty() {
        Vec::new()
    } else {
        target.split('/').filter(|s| !s.is_empty()).collect()
    };
    let mut common = 0usize;
    while common < from_parts.len()
        && common < to_parts.len()
        && from_parts[common] == to_parts[common]
    {
        common += 1;
    }
    let mut out: Vec<&str> = Vec::new();
    for _ in common..from_parts.len() {
        out.push("..");
    }
    for &seg in &to_parts[common..] {
        out.push(seg);
    }
    if out.is_empty() {
        ".".to_string()
    } else {
        out.join("/")
    }
}

#[allow(dead_code)]
fn _keep_pathbuf(_p: PathBuf) {}
