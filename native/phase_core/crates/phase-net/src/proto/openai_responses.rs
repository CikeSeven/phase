use std::collections::{BTreeMap, HashMap};

use serde_json::{Map, Value};

use crate::error::map_protocol_error;
use crate::proto::native_search::NativeSearchBlockState;
use crate::proto::part_assembler::PartAssembler;
use crate::proto::{ApiProtocol, PartKind, ProtoEvent, ProtocolStreamDecoder};
use crate::usage::UsageDecoder;

const CITATION_KEY: u64 = u64::MAX - 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
enum ResponseChannel {
    Summary,
    Reasoning,
    Content,
}

#[derive(Debug, Default)]
struct ResponseToolCall {
    call_id: Option<String>,
    name: Option<String>,
    arguments: String,
    complete: bool,
}

#[derive(Debug)]
struct ResponsePart {
    uid: u64,
    text: String,
    pending: String,
    emitted_length: usize,
    prefix: String,
    final_text: Option<String>,
    complete: bool,
}

impl ResponsePart {
    fn new(uid: u64) -> Self {
        Self {
            uid,
            text: String::new(),
            pending: String::new(),
            emitted_length: 0,
            prefix: String::new(),
            final_text: None,
            complete: false,
        }
    }

    fn has_pending(&self) -> bool {
        !self.pending.is_empty()
    }

    fn append(&mut self, chunk: &str) {
        if chunk.is_empty() {
            return;
        }
        self.text.push_str(chunk);
        self.pending.push_str(chunk);
    }

    fn apply_snapshot(&mut self, value: &str) {
        if let Some(extra) = value.strip_prefix(self.text.as_str()) {
            if !extra.is_empty() {
                self.text.push_str(extra);
                self.pending.push_str(extra);
            }
        }
    }

    fn consume_pending(&mut self) -> String {
        if self.pending.is_empty() {
            return String::new();
        }
        let out = std::mem::take(&mut self.pending);
        self.emitted_length = self.text.len();
        out
    }

    fn merge(&mut self, other: &ResponsePart) {
        if let Some(extra) = other.text.strip_prefix(self.text.as_str()) {
            if !extra.is_empty() {
                self.text.push_str(extra);
                self.pending.push_str(extra);
            }
        }
        if other.emitted_length > self.emitted_length
            && other.emitted_length <= self.text.len()
            && self.text.is_char_boundary(other.emitted_length)
        {
            self.emitted_length = other.emitted_length;
            self.prefix = other.prefix.clone();
            self.pending.clear();
            self.pending.push_str(&self.text[self.emitted_length..]);
        }
        if self.final_text.is_none() {
            self.final_text = other.final_text.clone();
        }
        self.complete |= other.complete;
    }
}

#[derive(Debug)]
struct ResponseItem {
    uid: u64,
    order: usize,
    output_index: Option<usize>,
    metadata: Map<String, Value>,
    separate_parts: bool,
    complete: bool,
    parts: BTreeMap<(ResponseChannel, usize), ResponsePart>,
    tool_call: ResponseToolCall,
    web_search: Option<NativeSearchBlockState>,
}

impl ResponseItem {
    fn new(uid: u64, order: usize) -> Self {
        Self {
            uid,
            order,
            output_index: None,
            metadata: Map::new(),
            separate_parts: false,
            complete: false,
            parts: BTreeMap::new(),
            tool_call: ResponseToolCall::default(),
            web_search: None,
        }
    }

    fn update(
        &mut self,
        next_part_uid: &mut u64,
        channel: ResponseChannel,
        index: usize,
        value: Option<&Value>,
        snapshot: bool,
        authoritative: bool,
    ) {
        let Some(text) = value.and_then(Value::as_str) else {
            return;
        };
        let part = self.parts.entry((channel, index)).or_insert_with(|| {
            let uid = *next_part_uid;
            *next_part_uid += 1;
            ResponsePart::new(uid)
        });
        if snapshot {
            part.apply_snapshot(text);
            if authoritative && !text.is_empty() {
                part.final_text = Some(text.to_string());
            }
            part.complete = true;
        } else if !part.complete {
            part.append(text);
        }
    }
}

/// OpenAI Responses API SSE decoder with exact parity to
/// `lib/providers/openai_responses/responses_decoder.dart`.
pub struct OpenAiResponsesDecoder {
    parts: PartAssembler,
    usage_decoder: UsageDecoder,
    items: HashMap<u64, ResponseItem>,
    by_id: HashMap<String, u64>,
    by_index: HashMap<usize, u64>,
    anonymous_item: Option<u64>,
    last_reasoning_part_uid: Option<u64>,
    last_content_part_uid: Option<u64>,
    last_web_search_uid: Option<u64>,
    citation_search: Option<NativeSearchBlockState>,
    next_uid: u64,
    next_item_order: usize,
    terminated: bool,
    finished: bool,
    normal_finish: Option<bool>,
    truncated: bool,
}

impl Default for OpenAiResponsesDecoder {
    fn default() -> Self {
        Self::new()
    }
}

impl OpenAiResponsesDecoder {
    pub fn new() -> Self {
        Self {
            parts: PartAssembler::new(),
            usage_decoder: UsageDecoder::new(ApiProtocol::OpenaiResponses),
            items: HashMap::new(),
            by_id: HashMap::new(),
            by_index: HashMap::new(),
            anonymous_item: None,
            last_reasoning_part_uid: None,
            last_content_part_uid: None,
            last_web_search_uid: None,
            citation_search: None,
            next_uid: 1,
            next_item_order: 0,
            terminated: false,
            finished: false,
            normal_finish: None,
            truncated: false,
        }
    }

    fn alloc_uid(&mut self) -> u64 {
        let uid = self.next_uid;
        self.next_uid += 1;
        uid
    }

    fn resolve_item(&mut self, event: &Map<String, Value>) -> u64 {
        let item_val = event.get("item").and_then(Value::as_object);
        let raw_id = event
            .get("item_id")
            .or_else(|| item_val.and_then(|m| m.get("id")));
        let id = raw_id
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(ToString::to_string);
        let index = parse_index(event.get("output_index"));

        let by_id = id.as_ref().and_then(|k| self.by_id.get(k).copied());
        let by_index = index.and_then(|k| self.by_index.get(&k).copied());
        let mut item_uid = by_id.or(by_index);

        if let (Some(uid_id), Some(uid_idx)) = (by_id, by_index) {
            if uid_id != uid_idx {
                let order_id = self.items[&uid_id].order;
                let order_idx = self.items[&uid_idx].order;
                let (target_uid, source_uid) = if order_id < order_idx {
                    (uid_id, uid_idx)
                } else {
                    (uid_idx, uid_id)
                };
                if let Some(source) = self.items.remove(&source_uid) {
                    let target = self.items.get_mut(&target_uid).unwrap();
                    for (key, src_part) in source.parts {
                        let src_part_uid = src_part.uid;
                        if let Some(existing) = target.parts.get_mut(&key) {
                            let existing_uid = existing.uid;
                            existing.merge(&src_part);
                            if self.last_reasoning_part_uid == Some(src_part_uid) {
                                self.last_reasoning_part_uid = Some(existing_uid);
                            }
                            if self.last_content_part_uid == Some(src_part_uid) {
                                self.last_content_part_uid = Some(existing_uid);
                            }
                        } else {
                            target.parts.insert(key, src_part);
                        }
                    }
                    target.metadata.extend(source.metadata);
                    target.complete |= source.complete;
                    target.separate_parts |= source.separate_parts;
                    if let Some(ws) = source.web_search {
                        if let Some(ref mut existing_ws) = target.web_search {
                            existing_ws.merge_from(&ws);
                        } else {
                            target.web_search = Some(ws);
                        }
                    }
                    if self.last_web_search_uid == Some(source_uid) {
                        self.last_web_search_uid = Some(target_uid);
                    }
                    for v in self.by_id.values_mut() {
                        if *v == source_uid {
                            *v = target_uid;
                        }
                    }
                    for v in self.by_index.values_mut() {
                        if *v == source_uid {
                            *v = target_uid;
                        }
                    }
                    if self.anonymous_item == Some(source_uid) {
                        self.anonymous_item = Some(target_uid);
                    }
                }
                item_uid = Some(target_uid);
            }
        }

        if id.is_none() && index.is_none() && item_uid.is_none() {
            item_uid = self.anonymous_item;
        }
        let uid = match item_uid {
            Some(u) => u,
            None => {
                let u = self.alloc_uid();
                let order = self.next_item_order;
                self.next_item_order += 1;
                self.items.insert(u, ResponseItem::new(u, order));
                u
            }
        };
        if id.is_none() && index.is_none() {
            self.anonymous_item = Some(uid);
        }
        if let Some(id_str) = id {
            if id_str.len() <= 64 {
                self.items.get_mut(&uid).unwrap().metadata.insert("itemId".into(), id_str.clone().into());
            }
            self.by_id.insert(id_str, uid);
        }
        let separate = event.contains_key("item_id")
            || event
                .get("item")
                .and_then(Value::as_object)
                .and_then(|m| m.get("id"))
                .and_then(Value::as_str)
                .map(|s| !s.is_empty())
                .unwrap_or(false)
            || index.is_some()
            || event.contains_key("summary_index")
            || event.contains_key("content_index");
        if let Some(idx) = index {
            self.by_index.insert(idx, uid);
            if let Some(it) = self.items.get_mut(&uid) {
                it.output_index = Some(idx);
            }
        }
        if let Some(it) = self.items.get_mut(&uid) {
            it.separate_parts |= separate;
            if let Some(obj) = item_val {
                if let Some(phase @ ("commentary" | "final_answer")) = obj.get("phase").and_then(Value::as_str) {
                    it.metadata.insert("phase".into(), phase.into());
                }
                if let Some(status @ ("completed" | "incomplete" | "in_progress")) = obj.get("status").and_then(Value::as_str) {
                    it.metadata.insert("status".into(), status.into());
                }
            }
        }
        uid
    }

    fn read_item(&mut self, uid: u64, value: Option<&Value>, out: &mut Vec<ProtoEvent>) {
        let Some(obj) = value.and_then(Value::as_object) else {
            return;
        };
        match obj.get("type").and_then(Value::as_str) {
            Some("reasoning") => {
                self.read_parts(uid, obj.get("summary"), ResponseChannel::Summary, out);
                self.read_parts(uid, obj.get("content"), ResponseChannel::Reasoning, out);
                let mut next_uid = self.next_uid;
                if let Some(item) = self.items.get_mut(&uid) {
                    item.update(
                        &mut next_uid,
                        ResponseChannel::Reasoning,
                        0,
                        obj.get("text"),
                        true,
                        true,
                    );
                }
                self.next_uid = next_uid;
                if let Some(replay) = extract_reasoning_item(obj) {
                    let mut pd = Map::new();
                    pd.insert("item".to_string(), Value::Object(replay));
                    self.parts.reasoning(uid, "", Some(pd), out);
                }
            }
            Some("message") => {
                self.read_parts(uid, obj.get("content"), ResponseChannel::Content, out);
            }
            Some("function_call") => {
                self.read_tool_call(uid, obj, true, out);
            }
            Some("video_metadata_call" | "video_read_call") => {
                self.read_native_video_call(uid, obj, out);
            }
            Some("web_search_call") => {
                self.read_web_search_call(uid, obj, "completed", out);
            }
            _ => {}
        }
        if let Some(item) = self.items.get_mut(&uid) {
            item.complete = true;
        }
    }

    fn read_web_search_call(
        &mut self,
        uid: u64,
        value: &Map<String, Value>,
        default_status: &str,
        out: &mut Vec<ProtoEvent>,
    ) {
        let snapshot = {
            let Some(item) = self.items.get_mut(&uid) else {
                return;
            };
            let state = item
                .web_search
                .get_or_insert_with(|| NativeSearchBlockState::new(None, default_status));
            state.set_call_id(value.get("id").and_then(Value::as_str));
            let status = value
                .get("status")
                .and_then(Value::as_str)
                .unwrap_or(default_status);
            state.set_status(status);
            if let Some(action) = value.get("action").and_then(Value::as_object) {
                state.set_action(action.get("type").and_then(Value::as_str));
                state.add_query(action.get("query").and_then(Value::as_str));
                if let Some(queries) = action.get("queries").and_then(Value::as_array) {
                    for q in queries {
                        state.add_query(q.as_str());
                    }
                }
                state.set_url(action.get("url").and_then(Value::as_str));
                state.set_pattern(action.get("pattern").and_then(Value::as_str));
                if let Some(sources) = action.get("sources").and_then(Value::as_array) {
                    for entry in sources {
                        let Some(obj) = entry.as_object() else {
                            continue;
                        };
                        let published_at = obj
                            .get("published_at")
                            .and_then(Value::as_str)
                            .or_else(|| obj.get("publishedAt").and_then(Value::as_str));
                        state.add_source(
                            obj.get("url").and_then(Value::as_str),
                            obj.get("title").and_then(Value::as_str),
                            obj.get("snippet").and_then(Value::as_str),
                            published_at,
                        );
                    }
                }
            }
            if let Some(err) = value.get("error") {
                if let Some(msg) = err.as_str() {
                    state.set_error(Some(msg));
                } else if let Some(msg) = err
                    .as_object()
                    .and_then(|o| o.get("message"))
                    .and_then(Value::as_str)
                {
                    state.set_error(Some(msg));
                }
            }
            if state.should_emit() {
                Some(state.take_snapshot())
            } else {
                None
            }
        };
        self.last_web_search_uid = Some(uid);
        if let Some(data) = snapshot {
            self.parts
                .provider(uid, "openai_responses", data, true, out);
        }
    }

    fn update_web_search_status(
        &mut self,
        uid: u64,
        call_id: Option<&str>,
        status: &str,
        out: &mut Vec<ProtoEvent>,
    ) {
        let snapshot = {
            let Some(item) = self.items.get_mut(&uid) else {
                return;
            };
            let state = item
                .web_search
                .get_or_insert_with(|| NativeSearchBlockState::new(None, status));
            state.set_call_id(call_id);
            state.set_status(status);
            if state.should_emit() {
                Some(state.take_snapshot())
            } else {
                None
            }
        };
        self.last_web_search_uid = Some(uid);
        if let Some(data) = snapshot {
            self.parts
                .provider(uid, "openai_responses", data, true, out);
        }
    }

    fn read_url_citation(&mut self, annotation: Option<&Value>, out: &mut Vec<ProtoEvent>) {
        let Some(obj) = annotation.and_then(Value::as_object) else {
            return;
        };
        if obj.get("type").and_then(Value::as_str) != Some("url_citation") {
            return;
        }
        let Some(url) = obj.get("url").and_then(Value::as_str) else {
            return;
        };
        if url.trim().is_empty() {
            return;
        }
        let title = obj.get("title").and_then(Value::as_str);
        if let Some(ws_uid) = self.last_web_search_uid {
            if let Some(item) = self.items.get_mut(&ws_uid) {
                if let Some(ref mut state) = item.web_search {
                    state.add_source(Some(url), title, None, None);
                    if state.should_emit() {
                        let data = state.take_snapshot();
                        self.parts
                            .provider(ws_uid, "openai_responses", data, true, out);
                    }
                    return;
                }
            }
        }
        let state = self
            .citation_search
            .get_or_insert_with(|| NativeSearchBlockState::new(None, "completed"));
        state.add_source(Some(url), title, None, None);
        if state.should_emit() {
            let data = state.take_snapshot();
            self.parts
                .provider(CITATION_KEY, "openai_responses", data, true, out);
        }
    }

    fn read_tool_call(
        &mut self,
        uid: u64,
        value: &Map<String, Value>,
        snapshot: bool,
        out: &mut Vec<ProtoEvent>,
    ) {
        let Some(item) = self.items.get_mut(&uid) else {
            return;
        };
        if let Some(cid) = value
            .get("call_id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            item.tool_call.call_id = Some(cid.to_string());
        }
        if let Some(name) = value
            .get("name")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            item.tool_call.name = Some(name.to_string());
        }
        let has_id_or_name = item.tool_call.call_id.is_some() || item.tool_call.name.is_some();
        let fragment = arguments_suffix(&mut item.tool_call, value.get("arguments"), snapshot);
        let call_id = item.tool_call.call_id.clone();
        let tool_name = item.tool_call.name.clone();
        if snapshot {
            item.tool_call.complete = true;
        }
        if has_id_or_name {
            self.parts
                .tool_call(uid, call_id, tool_name, fragment, None, out);
        }
    }

    fn read_native_video_call(
        &mut self,
        uid: u64,
        value: &Map<String, Value>,
        out: &mut Vec<ProtoEvent>,
    ) {
        let item_type = value
            .get("type")
            .and_then(Value::as_str)
            .unwrap_or("video_read_call");
        let is_meta = item_type == "video_metadata_call";
        let call_id = value
            .get("call_id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .or_else(|| {
                value
                    .get("id")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
            })
            .map(ToString::to_string);
        let tool_name = if is_meta {
            "video_metadata".to_string()
        } else {
            "video_read".to_string()
        };

        let mut replay_item = value.clone();
        if !replay_item.contains_key("execution") || replay_item["execution"].is_null() {
            replay_item.insert("execution".to_string(), Value::String("client".to_string()));
        }
        if !is_meta {
            replay_item.insert("status".to_string(), Value::String("completed".to_string()));
        }
        let execution_val = replay_item
            .get("execution")
            .cloned()
            .unwrap_or_else(|| Value::String("client".to_string()));

        let mut args = Map::new();
        if let Some(v) = value.get("video_id").filter(|v| v.is_string()) {
            args.insert("video_id".to_string(), v.clone());
        }
        if let Some(v) = value.get("file_id").filter(|v| v.is_string()) {
            args.insert("file_id".to_string(), v.clone());
        }
        args.insert("execution".to_string(), execution_val);
        if !is_meta {
            if let Some(v) = value.get("start_seconds").filter(|v| v.is_number()) {
                args.insert("start_seconds".to_string(), v.clone());
            }
            if let Some(v) = value.get("end_seconds").filter(|v| v.is_number()) {
                args.insert("end_seconds".to_string(), v.clone());
            }
            if let Some(v) = value.get("modalities").filter(|v| v.is_array()) {
                args.insert("modalities".to_string(), v.clone());
            }
            if let Some(v) = value.get("frames").filter(|v| v.is_object()) {
                args.insert("frames".to_string(), v.clone());
            }
            if let Some(v) = value.get("compression").filter(|v| v.is_number()) {
                args.insert("compression".to_string(), v.clone());
            }
        }
        let encoded_args = serde_json::to_string(&Value::Object(args)).unwrap_or_default();

        let fragment = if let Some(item) = self.items.get_mut(&uid) {
            if let Some(ref cid) = call_id {
                item.tool_call.call_id = Some(cid.clone());
            }
            item.tool_call.name = Some(tool_name.clone());
            item.tool_call.complete = true;
            arguments_suffix(&mut item.tool_call, Some(&Value::String(encoded_args)), true)
        } else {
            None
        };

        let mut pd = Map::new();
        pd.insert("item".to_string(), Value::Object(replay_item));
        self.parts
            .tool_call(uid, call_id, Some(tool_name), fragment, Some(pd), out);
    }

    fn read_tool_arguments(
        &mut self,
        uid: u64,
        value: Option<&Value>,
        snapshot: bool,
        out: &mut Vec<ProtoEvent>,
    ) {
        let Some(item) = self.items.get_mut(&uid) else {
            return;
        };
        let Some(fragment) = arguments_suffix(&mut item.tool_call, value, snapshot) else {
            return;
        };
        let call_id = item.tool_call.call_id.clone();
        let tool_name = item.tool_call.name.clone();
        self.parts
            .tool_call(uid, call_id, tool_name, Some(fragment), None, out);
    }

    fn read_parts(
        &mut self,
        uid: u64,
        parts: Option<&Value>,
        channel: ResponseChannel,
        out: &mut Vec<ProtoEvent>,
    ) {
        let Some(list) = parts.and_then(Value::as_array) else {
            return;
        };
        for (idx, part) in list.iter().enumerate() {
            self.read_part(uid, Some(part), channel, idx, true, out);
        }
    }

    fn read_part(
        &mut self,
        uid: u64,
        part: Option<&Value>,
        channel: ResponseChannel,
        index: usize,
        authoritative: bool,
        out: &mut Vec<ProtoEvent>,
    ) {
        let Some(obj) = part.and_then(Value::as_object) else {
            return;
        };
        let accepted = match channel {
            ResponseChannel::Summary => obj.get("type").and_then(Value::as_str) == Some("summary_text"),
            ResponseChannel::Reasoning => matches!(
                obj.get("type").and_then(Value::as_str),
                Some("reasoning_text" | "text")
            ),
            ResponseChannel::Content => obj.get("type").and_then(Value::as_str) == Some("output_text"),
        };
        if accepted {
            let mut next_uid = self.next_uid;
            if let Some(item) = self.items.get_mut(&uid) {
                item.update(
                    &mut next_uid,
                    channel,
                    index,
                    obj.get("text"),
                    true,
                    authoritative,
                );
            }
            self.next_uid = next_uid;
            if channel == ResponseChannel::Content {
                if let Some(annotations) = obj.get("annotations").and_then(Value::as_array) {
                    for annotation in annotations {
                        self.read_url_citation(Some(annotation), out);
                    }
                }
            }
        }
    }

    fn flush(&mut self, finish: bool, out: &mut Vec<ProtoEvent>) {
        // Never mix local arrival order with server indices in a single sort.
        let indexed = self.items.values().all(|item| item.output_index.is_some());
        let mut sorted_uids: Vec<_> = self
            .items
            .values()
            .map(|it| (if indexed { it.output_index } else { None }, it.order, it.uid))
            .collect();
        sorted_uids.sort_unstable();

        for (_, _, uid) in sorted_uids {
            for channel in [
                ResponseChannel::Summary,
                ResponseChannel::Reasoning,
                ResponseChannel::Content,
            ] {
                let (item_complete, separate_parts, keys) = {
                    let item = &self.items[&uid];
                    let keys: Vec<(ResponseChannel, usize)> = item
                        .parts
                        .keys()
                        .copied()
                        .filter(|(c, _)| *c == channel)
                        .collect();
                    (item.complete, item.separate_parts, keys)
                };

                let mut next_index = 0usize;
                for key in keys {
                    if !finish && !item_complete && key.1 != next_index {
                        break;
                    }
                    let is_reasoning = channel != ResponseChannel::Content;
                    let prev_uid = if is_reasoning {
                        self.last_reasoning_part_uid
                    } else {
                        self.last_content_part_uid
                    };

                    let (part_uid, emit_text, snapshot_text, part_complete) = {
                        let item = self.items.get_mut(&uid).unwrap();
                        let part = item.parts.get_mut(&key).unwrap();
                        let can_append = !part.complete
                            || part.emitted_length == 0
                            || prev_uid == Some(part.uid);
                        let emit_text = if part.has_pending() && can_append {
                            let had_emitted = part.emitted_length > 0;
                            let mut text = part.consume_pending();
                            if let Some(prev) = prev_uid {
                                if prev != part.uid && separate_parts {
                                    text = format!("\n\n{text}");
                                    if !had_emitted {
                                        part.prefix = "\n\n".to_string();
                                    }
                                }
                            }
                            Some(text)
                        } else {
                            None
                        };
                        let snap = if finish && is_reasoning {
                            part.final_text
                                .as_ref()
                                .map(|ft| format!("{}{}", part.prefix, ft))
                        } else {
                            None
                        };
                        (part.uid, emit_text, snap, part.complete)
                    };

                    if let Some(text) = emit_text {
                        if is_reasoning {
                            self.parts.reasoning(part_uid, &text, None, out);
                            self.last_reasoning_part_uid = Some(part_uid);
                        } else {
                            self.parts.text(part_uid, &text, out);
                            self.last_content_part_uid = Some(part_uid);
                        }
                    }
                    if let Some(snap) = snapshot_text {
                        self.parts.reasoning_snapshot(part_uid, &snap, out);
                    }
                    if !finish && !item_complete && !part_complete {
                        break;
                    }
                    next_index = key.1 + 1;
                }
            }
        }
    }

    fn finish_with(&mut self, complete: Option<bool>) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        self.finished = true;
        let mut out = Vec::new();
        self.flush(true, &mut out);
        let resolved_complete = self.normal_finish.or(complete).unwrap_or(false);
        // Metadata can arrive only in the final response snapshot.
        for item in self.items.values() {
            let mut data = Map::new();
            data.insert("itemOrder".into(), item.order.into());
            if let Some(index) = item.output_index {
                data.insert("outputIndex".into(), index.into());
            }
            self.parts.annotate(item.uid, PartKind::Reasoning, data.clone(), None);
            data.extend(item.metadata.clone());
            self.parts.annotate(item.uid, PartKind::ToolCall, data.clone(), None);
            for (&(channel, index), part) in &item.parts {
                if channel != ResponseChannel::Content {
                    continue;
                }
                let mut meta = data.clone();
                meta.insert("contentIndex".into(), index.into());
                if !part.prefix.is_empty() {
                    meta.insert("displaySeparator".into(), true.into());
                }
                let snapshot = part.final_text.as_ref().map(|text| format!("{}{text}", part.prefix));
                self.parts.annotate(part.uid, PartKind::Text, meta, snapshot);
            }
        }
        self.parts
            .finish(None, resolved_complete, self.truncated, &mut out);
        out
    }
}

impl ProtocolStreamDecoder for OpenAiResponsesDecoder {
    fn is_done(&self) -> bool {
        self.terminated || self.finished
    }

    fn parse(&mut self, data: &str) -> Vec<ProtoEvent> {
        if self.is_done() {
            return Vec::new();
        }
        if data.trim() == "[DONE]" {
            let complete = Some(self.normal_finish.unwrap_or(true));
            return self.finish_with(complete);
        }
        let Ok(decoded) = serde_json::from_str::<Value>(data) else {
            return Vec::new();
        };
        let Some(obj) = decoded.as_object() else {
            return Vec::new();
        };
        let mut out = Vec::new();

        if let Some(resp_obj) = obj.get("response").and_then(Value::as_object) {
            if let Some(model) = resp_obj.get("model").and_then(Value::as_str) {
                if !model.is_empty() {
                    out.push(ProtoEvent::ResponseModel(model.to_string()));
                }
            }
            if let Some(usage) = self.usage_decoder.add(resp_obj.get("usage")) {
                out.push(ProtoEvent::Usage(usage));
            }
        }

        let Some(event_type) = obj.get("type").and_then(Value::as_str) else {
            return out;
        };

        let mut done = false;
        match event_type {
            "response.output_text.delta"
            | "response.output_text.done"
            | "response.reasoning_summary_text.delta"
            | "response.reasoning_summary_text.done"
            | "response.reasoning_text.delta"
            | "response.reasoning_text.done" => {
                let channel = match event_type {
                    "response.output_text.delta" | "response.output_text.done" => {
                        ResponseChannel::Content
                    }
                    "response.reasoning_summary_text.delta"
                    | "response.reasoning_summary_text.done" => ResponseChannel::Summary,
                    _ => ResponseChannel::Reasoning,
                };
                let snapshot = event_type.ends_with(".done");
                let idx_field = if channel == ResponseChannel::Summary {
                    "summary_index"
                } else {
                    "content_index"
                };
                let idx = parse_index(obj.get(idx_field)).unwrap_or(0);
                let val_field = if snapshot { "text" } else { "delta" };
                let uid = self.resolve_item(obj);
                let mut next_uid = self.next_uid;
                if let Some(item) = self.items.get_mut(&uid) {
                    item.update(
                        &mut next_uid,
                        channel,
                        idx,
                        obj.get(val_field),
                        snapshot,
                        false,
                    );
                }
                self.next_uid = next_uid;
            }
            "response.reasoning_summary_part.done" => {
                let uid = self.resolve_item(obj);
                let idx = parse_index(obj.get("summary_index")).unwrap_or(0);
                self.read_part(
                    uid,
                    obj.get("part"),
                    ResponseChannel::Summary,
                    idx,
                    false,
                    &mut out,
                );
            }
            "response.content_part.done" => {
                let uid = self.resolve_item(obj);
                let part = obj.get("part");
                let channel = if part
                    .and_then(Value::as_object)
                    .and_then(|p| p.get("type"))
                    .and_then(Value::as_str)
                    == Some("reasoning_text")
                {
                    ResponseChannel::Reasoning
                } else {
                    ResponseChannel::Content
                };
                let idx = parse_index(obj.get("content_index")).unwrap_or(0);
                self.read_part(uid, part, channel, idx, false, &mut out);
            }
            "response.output_item.added" => {
                let uid = self.resolve_item(obj);
                if let Some(item_val) = obj.get("item").and_then(Value::as_object) {
                    match item_val.get("type").and_then(Value::as_str) {
                        Some("web_search_call") => {
                            self.read_web_search_call(uid, item_val, "searching", &mut out);
                        }
                        Some("function_call") => {
                            self.read_tool_call(uid, item_val, false, &mut out);
                        }
                        _ => {}
                    }
                }
                return out;
            }
            "response.web_search_call.in_progress"
            | "response.web_search_call.searching"
            | "response.web_search_call.completed" => {
                let uid = self.resolve_item(obj);
                let status = if event_type == "response.web_search_call.completed" {
                    "completed"
                } else {
                    "searching"
                };
                self.update_web_search_status(
                    uid,
                    obj.get("item_id").and_then(Value::as_str),
                    status,
                    &mut out,
                );
                return out;
            }
            "response.output_text.annotation.added" => {
                self.read_url_citation(obj.get("annotation"), &mut out);
                return out;
            }
            "response.function_call_arguments.delta" => {
                let uid = self.resolve_item(obj);
                self.read_tool_arguments(uid, obj.get("delta"), false, &mut out);
            }
            "response.function_call_arguments.done" => {
                let uid = self.resolve_item(obj);
                self.read_tool_arguments(uid, obj.get("arguments"), true, &mut out);
            }
            "response.output_item.done" => {
                let uid = self.resolve_item(obj);
                self.read_item(uid, obj.get("item"), &mut out);
            }
            "response.completed" | "response.incomplete" => {
                self.normal_finish = Some(event_type == "response.completed");
                if event_type == "response.incomplete" {
                    self.truncated = obj
                        .get("response")
                        .and_then(Value::as_object)
                        .and_then(|r| r.get("incomplete_details"))
                        .and_then(Value::as_object)
                        .and_then(|d| d.get("reason"))
                        .and_then(Value::as_str)
                        == Some("max_output_tokens");
                }
                if let Some(output) = obj
                    .get("response")
                    .and_then(Value::as_object)
                    .and_then(|r| r.get("output"))
                    .and_then(Value::as_array)
                {
                    for (idx, item_val) in output.iter().enumerate() {
                        let Some(item_obj) = item_val.as_object() else {
                            continue;
                        };
                        let mut synth = Map::new();
                        synth.insert("item".to_string(), Value::Object(item_obj.clone()));
                        synth.insert("output_index".to_string(), Value::from(idx as u64));
                        let uid = self.resolve_item(&synth);
                        self.read_item(uid, Some(item_val), &mut out);
                    }
                }
                done = true;
            }
            "response.failed" => {
                self.flush(false, &mut out);
                self.terminated = true;
                let err_src = obj.get("response").unwrap_or(&decoded);
                out.push(ProtoEvent::ResponseError(map_protocol_error(err_src)));
                return out;
            }
            "response.error" | "error" => {
                self.flush(false, &mut out);
                self.terminated = true;
                out.push(ProtoEvent::ResponseError(map_protocol_error(&decoded)));
                return out;
            }
            _ => return out,
        }

        self.flush(done, &mut out);
        if done {
            let complete = Some(self.normal_finish == Some(true));
            out.extend(self.finish_with(complete));
            if self.normal_finish == Some(true) {
                if let (Some(response), Some(ProtoEvent::ResponseEnd { cache_comparison, .. })) =
                    (obj.get("response"), out.last_mut())
                {
                    let result = &response["prompt_cache_diagnostics"];
                    let removed = response["input_transformations"].as_array().into_iter().flatten()
                        .filter(|item| item["type"] == "reasoning" && item["action"] == "removed"
                            && item["reason"] == "prefix_mismatch").count();
                    *cache_comparison = Some(Map::from_iter([
                        ("id".into(), response["id"].clone()),
                        ("type".into(), result["type"].clone()),
                        ("reason".into(), result["reason"].clone()),
                        ("removed".into(), removed.into()),
                    ]));
                }
            }
        }
        out
    }

    fn finish(&mut self) -> Vec<ProtoEvent> {
        self.finish_with(None)
    }
}

fn arguments_suffix(
    tool: &mut ResponseToolCall,
    value: Option<&Value>,
    snapshot: bool,
) -> Option<String> {
    let s = value.and_then(Value::as_str)?;
    if s.is_empty() {
        return None;
    }
    if !snapshot {
        tool.arguments.push_str(s);
        return Some(s.to_string());
    }
    let suffix = s.strip_prefix(tool.arguments.as_str())?;
    if suffix.is_empty() {
        return None;
    }
    tool.arguments.push_str(suffix);
    Some(suffix.to_string())
}

fn extract_reasoning_item(value: &Map<String, Value>) -> Option<Map<String, Value>> {
    let id = value.get("id").and_then(Value::as_str);
    let encrypted = value.get("encrypted_content").and_then(Value::as_str);
    if id.is_none() && encrypted.is_none() {
        return None;
    }
    let mut out = Map::new();
    out.insert("type".to_string(), Value::String("reasoning".to_string()));
    if let Some(id_str) = id {
        out.insert("id".to_string(), Value::String(id_str.to_string()));
    }
    if let Some(summary) = value.get("summary").filter(|v| v.is_array()) {
        out.insert("summary".to_string(), summary.clone());
    }
    if let Some(content) = value.get("content").filter(|v| v.is_array()) {
        out.insert("content".to_string(), content.clone());
    }
    if let Some(enc) = encrypted {
        out.insert(
            "encrypted_content".to_string(),
            Value::String(enc.to_string()),
        );
    }
    Some(out)
}

fn parse_index(value: Option<&Value>) -> Option<usize> {
    value.and_then(Value::as_u64).and_then(|v| usize::try_from(v).ok())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::{CompletedPart, ProtoEvent, ProtocolStreamDecoder};

    #[test]
    fn decodes_video_metadata_and_video_read_calls_idempotently() {
        let mut decoder = OpenAiResponsesDecoder::new();
        let ev1 = r#"{"type":"response.output_item.done","output_index":0,"item":{"id":"vm_1","type":"video_metadata_call","call_id":"call_m1","execution":"client","video_id":"vid_1"}}"#;
        let ev2 = r#"{"type":"response.output_item.done","output_index":1,"item":{"id":"vr_1","type":"video_read_call","call_id":"call_r1","status":"completed","video_id":"vid_1","start_seconds":0.0,"end_seconds":2.0,"modalities":["frames","audio"],"frames":{"fps":1.0}}}"#;
        let ev3 = r#"{"type":"response.completed","response":{"id":"resp_1","status":"completed","output":[{"id":"vm_1","type":"video_metadata_call","call_id":"call_m1","execution":"client","video_id":"vid_1"},{"id":"vr_1","type":"video_read_call","call_id":"call_r1","status":"completed","video_id":"vid_1","start_seconds":0.0,"end_seconds":2.0,"modalities":["frames","audio"],"frames":{"fps":1.0}}]}}"#;

        let mut events = Vec::new();
        events.extend(decoder.parse(ev1));
        events.extend(decoder.parse(ev2));
        events.extend(decoder.parse(ev3));

        let deltas: Vec<_> = events
            .iter()
            .filter_map(|e| match e {
                ProtoEvent::ToolCallDelta {
                    call_id,
                    tool_name,
                    arguments_fragment,
                    ..
                } if arguments_fragment.is_some() => Some((call_id, tool_name, arguments_fragment)),
                _ => None,
            })
            .collect();
        // 幂等去重：response.completed 重复携带同一 item 时不二次追加参数片段。
        assert_eq!(deltas.len(), 2);
        assert_eq!(deltas[0].0.as_deref(), Some("call_m1"));
        assert_eq!(deltas[0].1.as_deref(), Some("video_metadata"));
        let meta_args: Value =
            serde_json::from_str(deltas[0].2.as_deref().unwrap()).expect("valid json args");
        assert_eq!(meta_args["video_id"], "vid_1");

        assert_eq!(deltas[1].0.as_deref(), Some("call_r1"));
        assert_eq!(deltas[1].1.as_deref(), Some("video_read"));
        let read_args: Value =
            serde_json::from_str(deltas[1].2.as_deref().unwrap()).expect("valid json args");
        assert_eq!(read_args["end_seconds"], 2.0);

        let ends: Vec<_> = events
            .iter()
            .filter_map(|e| match e {
                ProtoEvent::PartEnd {
                    part:
                        CompletedPart::ToolCall {
                            tool_call_id,
                            provider_data,
                        },
                    ..
                } => Some((tool_call_id, provider_data)),
                _ => None,
            })
            .collect();
        assert_eq!(ends.len(), 2);
        assert_eq!(ends[0].0, "call_m1");
        assert_eq!(
            ends[0]
                .1
                .as_ref()
                .and_then(|m| m.get("item"))
                .and_then(|v| v.get("type"))
                .and_then(Value::as_str),
            Some("video_metadata_call")
        );
        assert_eq!(ends[1].0, "call_r1");
        assert_eq!(
            ends[1]
                .1
                .as_ref()
                .and_then(|m| m.get("item"))
                .and_then(|v| v.get("execution"))
                .and_then(Value::as_str),
            Some("client")
        );
    }
}
