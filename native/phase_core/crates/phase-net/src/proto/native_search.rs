use serde_json::{Map, Value};

#[derive(Debug, Clone)]
pub struct NativeSearchSourceEntry {
    pub url: String,
    pub title: Option<String>,
    pub snippet: Option<String>,
    pub published_at: Option<String>,
}

impl NativeSearchSourceEntry {
    fn to_value(&self) -> Value {
        let mut obj = Map::new();
        obj.insert("url".to_string(), Value::String(self.url.clone()));
        if let Some(ref title) = self.title {
            obj.insert("title".to_string(), Value::String(title.clone()));
        }
        if let Some(ref snippet) = self.snippet {
            obj.insert("snippet".to_string(), Value::String(snippet.clone()));
        }
        if let Some(ref published_at) = self.published_at {
            obj.insert(
                "publishedAt".to_string(),
                Value::String(published_at.clone()),
            );
        }
        Value::Object(obj)
    }
}

/// Shared native web search accumulator with 1:1 parity to
/// `lib/providers/native_search_block.dart`.
#[derive(Debug, Clone)]
pub struct NativeSearchBlockState {
    pub call_id: Option<String>,
    pub status: String,
    pub action: String,
    pub url: Option<String>,
    pub pattern: Option<String>,
    pub error: Option<String>,
    pub queries: Vec<String>,
    pub sources: Vec<NativeSearchSourceEntry>,
    emitted: bool,
    dirty: bool,
}

impl NativeSearchBlockState {
    pub fn new(call_id: Option<String>, status: &str) -> Self {
        let mut s = Self {
            call_id: None,
            status: normalize_status(status).to_string(),
            action: "search".to_string(),
            url: None,
            pattern: None,
            error: None,
            queries: Vec::new(),
            sources: Vec::new(),
            emitted: false,
            dirty: false,
        };
        s.set_call_id(call_id.as_deref());
        s.dirty = false;
        s
    }

    pub fn has_content(&self) -> bool {
        !self.queries.is_empty()
            || !self.sources.is_empty()
            || self.url.as_deref().is_some_and(|v| !v.is_empty())
            || self.pattern.as_deref().is_some_and(|v| !v.is_empty())
            || self.error.as_deref().is_some_and(|v| !v.is_empty())
    }

    pub fn should_emit(&self) -> bool {
        !self.emitted || self.dirty
    }

    pub fn set_call_id(&mut self, value: Option<&str>) {
        let Some(trimmed) = clean_optional(value) else {
            return;
        };
        if self.call_id.as_deref() == Some(trimmed.as_str()) {
            return;
        }
        self.call_id = Some(trimmed);
        self.dirty = true;
    }

    pub fn set_status(&mut self, next: &str) {
        let normalized = normalize_status(next);
        if normalized == "searching"
            && (self.status == "completed" || self.status == "failed")
            && self.emitted
        {
            return;
        }
        if self.status == normalized {
            return;
        }
        self.status = normalized.to_string();
        self.dirty = true;
    }

    pub fn set_action(&mut self, next: Option<&str>) {
        let normalized = match next {
            Some("open_page") => "open_page",
            Some("find_in_page") => "find_in_page",
            Some("search") => "search",
            _ => return,
        };
        if self.action == normalized {
            return;
        }
        self.action = normalized.to_string();
        self.dirty = true;
    }

    pub fn set_url(&mut self, value: Option<&str>) {
        let Some(trimmed) = clean_optional(value) else {
            return;
        };
        if self.url.as_deref() == Some(trimmed.as_str()) {
            return;
        }
        self.url = Some(trimmed);
        self.dirty = true;
    }

    pub fn set_pattern(&mut self, value: Option<&str>) {
        let Some(trimmed) = clean_optional(value) else {
            return;
        };
        if self.pattern.as_deref() == Some(trimmed.as_str()) {
            return;
        }
        self.pattern = Some(trimmed);
        self.dirty = true;
    }

    pub fn set_error(&mut self, value: Option<&str>) {
        let Some(trimmed) = clean_optional(value) else {
            return;
        };
        if self.error.as_deref() == Some(trimmed.as_str()) {
            return;
        }
        self.error = Some(trimmed);
        self.dirty = true;
    }

    pub fn add_query(&mut self, value: Option<&str>) {
        let Some(trimmed) = clean_optional(value) else {
            return;
        };
        if self.queries.iter().any(|q| q == &trimmed) {
            return;
        }
        self.queries.push(trimmed);
        self.dirty = true;
    }

    pub fn add_source(
        &mut self,
        url: Option<&str>,
        title: Option<&str>,
        snippet: Option<&str>,
        published_at: Option<&str>,
    ) {
        let Some(trimmed_url) = clean_optional(url) else {
            return;
        };
        let clean_title = clean_optional(title);
        let clean_snippet = clean_optional(snippet);
        let clean_published = clean_optional(published_at);
        for existing in &mut self.sources {
            if existing.url != trimmed_url {
                continue;
            }
            if existing.title.is_none() && clean_title.is_some() {
                existing.title = clean_title;
                self.dirty = true;
            }
            if existing.snippet.is_none() && clean_snippet.is_some() {
                existing.snippet = clean_snippet;
                self.dirty = true;
            }
            if existing.published_at.is_none() && clean_published.is_some() {
                existing.published_at = clean_published;
                self.dirty = true;
            }
            return;
        }
        self.sources.push(NativeSearchSourceEntry {
            url: trimmed_url,
            title: clean_title,
            snippet: clean_snippet,
            published_at: clean_published,
        });
        self.dirty = true;
    }

    pub fn merge_from(&mut self, other: &NativeSearchBlockState) {
        self.set_call_id(other.call_id.as_deref());
        if other.status == "failed" {
            self.set_status("failed");
        } else if other.status == "completed" {
            self.set_status("completed");
        }
        self.set_action(Some(other.action.as_str()));
        self.set_url(other.url.as_deref());
        self.set_pattern(other.pattern.as_deref());
        self.set_error(other.error.as_deref());
        for q in &other.queries {
            self.add_query(Some(q.as_str()));
        }
        for s in &other.sources {
            self.add_source(
                Some(s.url.as_str()),
                s.title.as_deref(),
                s.snippet.as_deref(),
                s.published_at.as_deref(),
            );
        }
    }

    pub fn take_snapshot(&mut self) -> Map<String, Value> {
        self.emitted = true;
        self.dirty = false;
        let mut out = Map::new();
        out.insert(
            "kind".to_string(),
            Value::String("native_web_search".to_string()),
        );
        out.insert("status".to_string(), Value::String(self.status.clone()));
        out.insert("action".to_string(), Value::String(self.action.clone()));
        if let Some(ref call_id) = self.call_id {
            if !call_id.is_empty() {
                out.insert("callId".to_string(), Value::String(call_id.clone()));
            }
        }
        if !self.queries.is_empty() {
            out.insert(
                "queries".to_string(),
                Value::Array(
                    self.queries
                        .iter()
                        .map(|q| Value::String(q.clone()))
                        .collect(),
                ),
            );
        }
        if let Some(ref url) = self.url {
            if !url.is_empty() {
                out.insert("url".to_string(), Value::String(url.clone()));
            }
        }
        if let Some(ref pattern) = self.pattern {
            if !pattern.is_empty() {
                out.insert("pattern".to_string(), Value::String(pattern.clone()));
            }
        }
        if !self.sources.is_empty() {
            out.insert(
                "sources".to_string(),
                Value::Array(self.sources.iter().map(|s| s.to_value()).collect()),
            );
        }
        if let Some(ref error) = self.error {
            if !error.is_empty() {
                out.insert("error".to_string(), Value::String(error.clone()));
            }
        }
        out
    }
}

fn normalize_status(raw: &str) -> &'static str {
    match raw {
        "searching" | "in_progress" => "searching",
        "failed" => "failed",
        _ => "completed",
    }
}

fn clean_optional(value: Option<&str>) -> Option<String> {
    let trimmed = value?.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}
