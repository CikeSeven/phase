/// Splits leading `<think>...</think>` blocks in OpenAI Completions content streams
/// into the reasoning channel with exact parity to `think_tag_filter.dart`.
#[derive(Debug, Default)]
pub struct ThinkTagSplitter {
    decided: bool,
    thinking: bool,
    buffer: String,
}

impl ThinkTagSplitter {
    const OPEN_TAG: &'static str = "<think>";
    const CLOSE_TAG: &'static str = "</think>";

    pub fn new() -> Self {
        Self::default()
    }

    pub fn push(&mut self, delta: &str) -> (String, String) {
        let mut content = String::new();
        let mut reasoning = String::new();
        self.buffer.push_str(delta);

        while !self.buffer.is_empty() {
            if !self.decided {
                let first_non_ws = self
                    .buffer
                    .bytes()
                    .position(|b| !matches!(b, b' ' | b'\t' | b'\n' | b'\r'));
                let Some(start) = first_non_ws else {
                    break;
                };
                let rest = &self.buffer[start..];
                if rest.len() < Self::OPEN_TAG.len() && Self::OPEN_TAG.starts_with(rest) {
                    break;
                }
                self.decided = true;
                if rest.starts_with(Self::OPEN_TAG) {
                    self.thinking = true;
                    self.buffer.drain(..start + Self::OPEN_TAG.len());
                    continue;
                }
                content.push_str(&self.buffer);
                self.buffer.clear();
                break;
            }
            if self.thinking {
                if let Some(close_idx) = self.buffer.find(Self::CLOSE_TAG) {
                    reasoning.push_str(&self.buffer[..close_idx]);
                    self.buffer.drain(..close_idx + Self::CLOSE_TAG.len());
                    self.thinking = false;
                    continue;
                }
                let keep = suffix_prefix_overlap(&self.buffer, Self::CLOSE_TAG);
                let emit_len = self.buffer.len() - keep;
                reasoning.push_str(&self.buffer[..emit_len]);
                self.buffer.drain(..emit_len);
                break;
            }
            content.push_str(&self.buffer);
            self.buffer.clear();
            break;
        }
        (content, reasoning)
    }

    pub fn flush(&mut self) -> (String, String) {
        if self.buffer.is_empty() {
            return (String::new(), String::new());
        }
        let text = std::mem::take(&mut self.buffer);
        if self.thinking {
            (String::new(), text)
        } else {
            (text, String::new())
        }
    }
}

fn suffix_prefix_overlap(text: &str, tag: &str) -> usize {
    let max_len = text.len().min(tag.len().saturating_sub(1));
    let bytes = text.as_bytes();
    let tag_bytes = tag.as_bytes();
    for len in (1..=max_len).rev() {
        if text.is_char_boundary(bytes.len() - len)
            && &bytes[bytes.len() - len..] == &tag_bytes[..len]
        {
            return len;
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splits_tag_across_arbitrary_chunks() {
        let mut s = ThinkTagSplitter::new();
        let mut content = String::new();
        let mut reasoning = String::new();
        for piece in ["<thi", "nk>先想", "一想</th", "ink>正文答案"] {
            let (c, r) = s.push(piece);
            content.push_str(&c);
            reasoning.push_str(&r);
        }
        let (c, r) = s.flush();
        content.push_str(&c);
        reasoning.push_str(&r);
        assert_eq!(reasoning, "先想一想");
        assert_eq!(content, "正文答案");
    }

    #[test]
    fn ignores_mid_stream_think_tags() {
        let mut s = ThinkTagSplitter::new();
        let (c, r) = s.push("Normal text with <think>tag</think>");
        assert_eq!(c, "Normal text with <think>tag</think>");
        assert!(r.is_empty());
    }

    #[test]
    fn tolerates_leading_whitespace_before_think_tag() {
        let mut s = ThinkTagSplitter::new();
        let mut content = String::new();
        let mut reasoning = String::new();
        for piece in ["\n", "  <thi", "nk>思考</think>正文"] {
            let (c, r) = s.push(piece);
            content.push_str(&c);
            reasoning.push_str(&r);
        }
        let (c, r) = s.flush();
        content.push_str(&c);
        reasoning.push_str(&r);
        assert_eq!(reasoning, "思考");
        assert_eq!(content, "正文");
    }

    #[test]
    fn preserves_leading_whitespace_when_not_think_tag() {
        let mut s = ThinkTagSplitter::new();
        let (c, r) = s.push("\n\nNormal");
        assert_eq!(c, "\n\nNormal");
        assert!(r.is_empty());
    }
}
