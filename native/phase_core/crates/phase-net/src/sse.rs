use crate::error::{map_protocol_error_str, NetError};

/// Streaming SSE parser matching Dart `decodeSseDataLines` semantics 1:1:
/// - Handles arbitrary TCP chunk splits including split multi-byte UTF-8 sequences.
/// - Handles both `\r\n` and `\n` line terminators.
/// - Flushes complete JSON lines immediately even without trailing blank lines.
/// - Emits `[DONE]` as a data frame.
/// - Detects non-SSE HTTP 200 JSON error bodies on EOF and surfaces a typed [NetError].
pub struct SseLineDecoder {
    utf8_pending: Vec<u8>,
    line_buf: String,
    pending_data: Vec<String>,
    non_sse_body: String,
    saw_data: bool,
}

impl Default for SseLineDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl SseLineDecoder {
    pub fn new() -> Self {
        Self {
            utf8_pending: Vec::new(),
            line_buf: String::new(),
            pending_data: Vec::new(),
            non_sse_body: String::new(),
            saw_data: false,
        }
    }

    /// Feeds raw HTTP response bytes and returns all complete SSE `data:` payloads ready now.
    pub fn push_bytes(&mut self, bytes: &[u8]) -> Vec<String> {
        let mut out = Vec::new();
        if bytes.is_empty() {
            return out;
        }
        let decoded = self.decode_utf8_incremental(bytes);
        if decoded.is_empty() {
            return out;
        }
        self.line_buf.push_str(&decoded);

        // Drain all complete lines terminated by `\n` (stripping optional preceding `\r`).
        let mut consumed = 0usize;
        while let Some(rel_nl) = self.line_buf[consumed..].find('\n') {
            let nl_idx = consumed + rel_nl;
            let raw_line = &self.line_buf[consumed..nl_idx];
            let line = raw_line.strip_suffix('\r').unwrap_or(raw_line).to_string();
            consumed = nl_idx + 1;
            self.process_line(&line, &mut out);
        }
        if consumed > 0 {
            self.line_buf.drain(..consumed);
        }
        out
    }

    /// Finalizes the stream at EOF, returning any trailing payloads or a non-SSE HTTP 200 error.
    pub fn finish(&mut self) -> Result<Vec<String>, NetError> {
        let mut out = Vec::new();
        if !self.utf8_pending.is_empty() {
            let lossy = String::from_utf8_lossy(&self.utf8_pending).into_owned();
            self.utf8_pending.clear();
            self.line_buf.push_str(&lossy);
        }
        if !self.line_buf.is_empty() {
            let tail = std::mem::take(&mut self.line_buf);
            let line = tail.strip_suffix('\r').unwrap_or(&tail);
            self.process_line(line, &mut out);
        }
        if !self.pending_data.is_empty() {
            out.push(self.pending_data.join("\n"));
            self.pending_data.clear();
        }
        if !self.saw_data && !self.non_sse_body.trim().is_empty() {
            return Err(map_protocol_error_str(&self.non_sse_body));
        }
        Ok(out)
    }

    fn decode_utf8_incremental(&mut self, chunk: &[u8]) -> String {
        let mut out = String::new();
        let data: &[u8] = if self.utf8_pending.is_empty() {
            chunk
        } else {
            self.utf8_pending.extend_from_slice(chunk);
            &self.utf8_pending
        };

        let mut offset = 0usize;
        let mut carry: Option<Vec<u8>> = None;
        while offset < data.len() {
            match std::str::from_utf8(&data[offset..]) {
                Ok(valid) => {
                    out.push_str(valid);
                    offset = data.len();
                }
                Err(err) => {
                    let valid_up_to = err.valid_up_to();
                    if valid_up_to > 0 {
                        // Safe because `valid_up_to` is guaranteed valid UTF-8.
                        out.push_str(
                            std::str::from_utf8(&data[offset..offset + valid_up_to]).unwrap(),
                        );
                    }
                    offset += valid_up_to;
                    if let Some(error_len) = err.error_len() {
                        // Invalid byte sequence: emit replacement char and advance.
                        out.push('\u{FFFD}');
                        offset += error_len;
                    } else {
                        // Incomplete multi-byte UTF-8 sequence at chunk tail: hold for next chunk.
                        carry = Some(data[offset..].to_vec());
                        break;
                    }
                }
            }
        }
        self.utf8_pending = carry.unwrap_or_default();
        out
    }

    fn process_line(&mut self, line: &str, out: &mut Vec<String>) {
        if line.is_empty() {
            if !self.saw_data && !self.non_sse_body.is_empty() {
                self.non_sse_body.push('\n');
            }
            if !self.pending_data.is_empty() {
                out.push(self.pending_data.join("\n"));
                self.pending_data.clear();
            }
            return;
        }
        if !line.starts_with("data:") {
            if !self.saw_data
                && !line.starts_with(':')
                && !line.starts_with("event:")
                && !line.starts_with("id:")
                && !line.starts_with("retry:")
            {
                self.non_sse_body.push_str(line);
                self.non_sse_body.push('\n');
            }
            return;
        }
        if !self.saw_data {
            self.saw_data = true;
            self.non_sse_body.clear();
        }
        let mut data = &line[5..];
        if let Some(stripped) = data.strip_prefix(' ') {
            data = stripped;
        }
        if !self.pending_data.is_empty() && sse_payload_state(data) == PayloadState::Complete {
            let previous = self.pending_data.join("\n");
            if data.trim() == "[DONE]" || sse_payload_state(&previous) == PayloadState::Invalid {
                out.push(previous);
                self.pending_data.clear();
            }
        }
        self.pending_data.push(data.to_string());
        let payload = self.pending_data.join("\n");
        if sse_payload_state(&payload) == PayloadState::Complete {
            out.push(payload);
            self.pending_data.clear();
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PayloadState {
    Complete,
    Incomplete,
    Invalid,
}

fn sse_payload_state(data: &str) -> PayloadState {
    if data.trim() == "[DONE]" {
        return PayloadState::Complete;
    }
    match serde_json::from_str::<serde_json::Value>(data) {
        Ok(_) => PayloadState::Complete,
        Err(err) => {
            if err.is_eof() {
                PayloadState::Incomplete
            } else {
                PayloadState::Invalid
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::NetErrorCategory;

    #[test]
    fn splits_utf8_and_blank_lineless_json_frames() {
        let mut dec = SseLineDecoder::new();
        let raw = "data: {\"text\":\"你好🚀\"}\ndata: [DONE]\n";
        let bytes = raw.as_bytes();
        let mut frames = Vec::new();
        // Feed 2 bytes at a time to deliberately split multi-byte UTF-8 chars!
        for chunk in bytes.chunks(2) {
            frames.extend(dec.push_bytes(chunk));
        }
        frames.extend(dec.finish().unwrap());
        assert_eq!(frames, vec!["{\"text\":\"你好🚀\"}", "[DONE]"]);
    }

    #[test]
    fn detects_http_200_non_sse_json_error() {
        let mut dec = SseLineDecoder::new();
        let frames = dec.push_bytes(
            br#"{"error":{"type":"rate_limit_error","message":"too many requests"}}"#,
        );
        assert!(frames.is_empty());
        let err = dec.finish().unwrap_err();
        assert_eq!(err.category, NetErrorCategory::RateLimit);
        assert_eq!(err.message, "too many requests");
    }
}
