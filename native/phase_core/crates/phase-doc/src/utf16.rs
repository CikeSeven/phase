//! Fast UTF-8 byte offset -> UTF-16 code-unit offset conversion.
//!
//! Dart `String` indexes in UTF-16 code units while Rust slices in UTF-8 bytes.
//! Every highlight run, inline span, and source offset returned across FFI uses
//! UTF-16 code units computed directly in Rust.

const STRIDE: usize = 64;

/// Precomputed checkpoint index enabling O(1) UTF-8 byte -> UTF-16 conversion.
#[derive(Debug, Clone)]
pub struct Utf16Index<'a> {
    text: &'a str,
    ascii_only: bool,
    /// Cumulative UTF-16 length at each `STRIDE`-aligned byte boundary (or next char boundary).
    checkpoints: Vec<(usize, u32)>,
    total_u16: u32,
}

impl<'a> Utf16Index<'a> {
    pub fn new(text: &'a str) -> Self {
        if text.is_ascii() {
            return Self {
                text,
                ascii_only: true,
                checkpoints: Vec::new(),
                total_u16: text.len() as u32,
            };
        }
        let mut checkpoints = Vec::with_capacity(text.len() / STRIDE + 2);
        let mut u16_acc: u32 = 0;
        let mut next_mark: usize = 0;
        for (byte_idx, ch) in text.char_indices() {
            if byte_idx >= next_mark {
                checkpoints.push((byte_idx, u16_acc));
                next_mark = byte_idx + STRIDE;
            }
            u16_acc += ch.len_utf16() as u32;
        }
        checkpoints.push((text.len(), u16_acc));
        Self {
            text,
            ascii_only: false,
            checkpoints,
            total_u16: u16_acc,
        }
    }

    #[inline]
    pub fn total_u16(&self) -> u32 {
        self.total_u16
    }

    /// Converts a UTF-8 byte offset (clamped to valid char boundary) into UTF-16 code units.
    #[inline]
    pub fn byte_to_u16(&self, byte_idx: usize) -> u32 {
        let clamped = byte_idx.min(self.text.len());
        if self.ascii_only {
            return clamped as u32;
        }
        if clamped == 0 {
            return 0;
        }
        if clamped == self.text.len() {
            return self.total_u16;
        }
        // Binary search checkpoint <= clamped.
        let pos = match self.checkpoints.binary_search_by_key(&clamped, |&(b, _)| b) {
            Ok(i) => return self.checkpoints[i].1,
            Err(i) => i.saturating_sub(1),
        };
        let (mut b, mut u16_acc) = self.checkpoints[pos];
        let slice = &self.text[b..];
        for ch in slice.chars() {
            if b >= clamped {
                break;
            }
            let next_b = b + ch.len_utf8();
            if next_b > clamped {
                break;
            }
            u16_acc += ch.len_utf16() as u32;
            b = next_b;
        }
        u16_acc
    }
}

/// Counts UTF-16 code units in `s` with an ASCII fast path.
#[inline]
pub fn str_u16_len(s: &str) -> u32 {
    if s.is_ascii() {
        s.len() as u32
    } else {
        s.encode_utf16().count() as u32
    }
}

/// Monotonic single-pass cursor for converting sorted UTF-8 byte offsets to UTF-16.
pub struct Utf16Cursor<'a> {
    text: &'a str,
    ascii_only: bool,
    byte_pos: usize,
    u16_pos: u32,
}

impl<'a> Utf16Cursor<'a> {
    pub fn new(text: &'a str) -> Self {
        Self {
            text,
            ascii_only: text.is_ascii(),
            byte_pos: 0,
            u16_pos: 0,
        }
    }

    /// Advances forward to `target_byte` (or resets if `target_byte < byte_pos`).
    #[inline]
    pub fn advance_to(&mut self, target_byte: usize) -> u32 {
        let target = target_byte.min(self.text.len());
        if self.ascii_only {
            self.byte_pos = target;
            self.u16_pos = target as u32;
            return self.u16_pos;
        }
        if target < self.byte_pos {
            self.byte_pos = 0;
            self.u16_pos = 0;
        }
        if target == self.byte_pos {
            return self.u16_pos;
        }
        let slice = &self.text[self.byte_pos..];
        for ch in slice.chars() {
            let next_b = self.byte_pos + ch.len_utf8();
            if next_b > target {
                break;
            }
            self.u16_pos += ch.len_utf16() as u32;
            self.byte_pos = next_b;
            if self.byte_pos == target {
                break;
            }
        }
        self.u16_pos
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ascii_cjk_emoji_offsets_match_utf16() {
        let s = "Hello 相月 😀🎉 world!";
        let idx = Utf16Index::new(s);
        let mut cursor = Utf16Cursor::new(s);
        let mut expected_u16 = 0u32;
        for (byte_i, ch) in s.char_indices() {
            assert_eq!(idx.byte_to_u16(byte_i), expected_u16);
            assert_eq!(cursor.advance_to(byte_i), expected_u16);
            expected_u16 += ch.len_utf16() as u32;
        }
        assert_eq!(idx.byte_to_u16(s.len()), expected_u16);
        assert_eq!(idx.total_u16(), expected_u16);
        assert_eq!(cursor.advance_to(s.len()), expected_u16);
    }

    #[test]
    fn long_multibyte_checkpoints_are_exact() {
        let s = "中文测试🚀abc".repeat(80);
        let idx = Utf16Index::new(&s);
        let mut expected = 0u32;
        for (b, ch) in s.char_indices() {
            assert_eq!(idx.byte_to_u16(b), expected);
            expected += ch.len_utf16() as u32;
        }
        assert_eq!(idx.total_u16(), expected);
    }
}
