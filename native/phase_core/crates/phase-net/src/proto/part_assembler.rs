use std::collections::HashMap;

use serde_json::{Map, Value};

use crate::proto::{CompletedPart, PartKind, ProtoEvent};
use crate::usage::TokenUsageData;

#[derive(Debug)]
struct BlockState {
    part_id: String,
    kind: PartKind,
    text: String,
    protocol: Option<String>,
    provider_data: Option<Map<String, Value>>,
    call_id: Option<String>,
    started: bool,
    ended: bool,
    has_text: bool,
}

/// Shared part-ID allocator and lifecycle assembler matching `lib/providers/part_assembler.dart` 1:1.
pub struct PartAssembler {
    blocks: HashMap<(PartKind, u64), usize>,
    order: Vec<BlockState>,
    next_text: usize,
    next_reasoning: usize,
    next_tool: usize,
    next_provider: usize,
    visible: bool,
    finished: bool,
}

impl Default for PartAssembler {
    fn default() -> Self {
        Self::new()
    }
}

impl PartAssembler {
    pub fn new() -> Self {
        Self {
            blocks: HashMap::new(),
            order: Vec::new(),
            next_text: 0,
            next_reasoning: 0,
            next_tool: 0,
            next_provider: 0,
            visible: false,
            finished: false,
        }
    }

    pub fn text(&mut self, key: u64, delta: &str, out: &mut Vec<ProtoEvent>) {
        if delta.is_empty() {
            return;
        }
        let idx = self.get_or_create(key, PartKind::Text);
        self.start(idx, out);
        let b = &mut self.order[idx];
        b.text.push_str(delta);
        b.has_text = true;
        self.visible = true;
        out.push(ProtoEvent::TextDelta {
            part_id: b.part_id.clone(),
            text: delta.to_string(),
        });
    }

    // Final item metadata can arrive after text/tool deltas. Amend PartEnd only.
    pub fn annotate(
        &mut self,
        key: u64,
        kind: PartKind,
        metadata: Map<String, Value>,
        snapshot: Option<String>,
    ) {
        if let Some(&idx) = self.blocks.get(&(kind, key)) {
            let block = &mut self.order[idx];
            if !block.ended {
                block.provider_data.get_or_insert_with(Map::new).extend(metadata);
                if let Some(text) = snapshot {
                    block.text = text;
                }
            }
        }
    }

    pub fn reasoning(
        &mut self,
        key: u64,
        delta: &str,
        provider_data: Option<Map<String, Value>>,
        out: &mut Vec<ProtoEvent>,
    ) {
        if delta.is_empty() && provider_data.is_none() {
            return;
        }
        let idx = self.get_or_create(key, PartKind::Reasoning);
        self.start(idx, out);
        let b = &mut self.order[idx];
        if let Some(pd) = provider_data {
            let target = b.provider_data.get_or_insert_with(Map::new);
            for (k, v) in pd {
                // Anthropic signature_delta can stream across multiple chunks; append instead of overwriting.
                if k == "signature" {
                    if let (Some(prev), Some(next)) = (
                        target
                            .get("signature")
                            .and_then(Value::as_str)
                            .filter(|s| !s.is_empty()),
                        v.as_str().filter(|s| !s.is_empty()),
                    ) {
                        let combined = format!("{prev}{next}");
                        target.insert(k, Value::String(combined));
                        continue;
                    }
                }
                target.insert(k, v);
            }
        }
        if delta.is_empty() {
            return;
        }
        b.text.push_str(delta);
        b.has_text = true;
        self.visible = true;
        out.push(ProtoEvent::ReasoningDelta {
            part_id: b.part_id.clone(),
            text: delta.to_string(),
        });
    }

    pub fn reasoning_snapshot(&mut self, key: u64, text: &str, out: &mut Vec<ProtoEvent>) {
        if text.is_empty() {
            return;
        }
        let idx = self.get_or_create(key, PartKind::Reasoning);
        self.start(idx, out);
        let b = &mut self.order[idx];
        b.text.clear();
        b.text.push_str(text);
        b.has_text = true;
        self.visible = true;
    }

    pub fn tool_call(
        &mut self,
        key: u64,
        call_id: Option<String>,
        tool_name: Option<String>,
        arguments_fragment: Option<String>,
        provider_data: Option<Map<String, Value>>,
        out: &mut Vec<ProtoEvent>,
    ) {
        if call_id.is_none()
            && tool_name.is_none()
            && arguments_fragment.is_none()
            && provider_data.is_none()
        {
            return;
        }
        let idx = self.get_or_create(key, PartKind::ToolCall);
        self.start(idx, out);
        let b = &mut self.order[idx];
        if let Some(ref cid) = call_id {
            if !cid.is_empty() {
                b.call_id = Some(cid.clone());
            }
        }
        if let Some(ref frag) = arguments_fragment {
            b.text.push_str(frag);
        }
        if let Some(ref pd) = provider_data {
            let target = b.provider_data.get_or_insert_with(Map::new);
            for (k, v) in pd {
                target.insert(k.clone(), v.clone());
            }
        }
        self.visible = true;
        out.push(ProtoEvent::ToolCallDelta {
            part_id: b.part_id.clone(),
            call_id,
            tool_name,
            arguments_fragment,
            provider_data,
        });
    }

    pub fn provider(
        &mut self,
        key: u64,
        protocol: &str,
        data: Map<String, Value>,
        visible: bool,
        out: &mut Vec<ProtoEvent>,
    ) {
        let idx = self.get_or_create(key, PartKind::Provider);
        if self.order[idx].ended {
            return;
        }
        self.start(idx, out);
        let b = &mut self.order[idx];
        b.protocol = Some(protocol.to_string());
        b.provider_data = Some(data.clone());
        if visible {
            self.visible = true;
        }
        out.push(ProtoEvent::ProviderDelta {
            part_id: b.part_id.clone(),
            protocol: protocol.to_string(),
            data,
        });
    }

    pub fn close(&mut self, key: u64, out: &mut Vec<ProtoEvent>) {
        for kind in [
            PartKind::Text,
            PartKind::Reasoning,
            PartKind::ToolCall,
            PartKind::Provider,
        ] {
            if let Some(&idx) = self.blocks.get(&(kind, key)) {
                self.end(idx, out);
            }
        }
    }

    pub fn finish(
        &mut self,
        usage: Option<TokenUsageData>,
        complete: bool,
        truncated: bool,
        out: &mut Vec<ProtoEvent>,
    ) {
        if self.finished {
            return;
        }
        self.finished = true;
        let len = self.order.len();
        for idx in 0..len {
            self.end(idx, out);
        }
        if let Some(u) = usage {
            out.push(ProtoEvent::Usage(u));
        }
        out.push(ProtoEvent::ResponseEnd {
            cache_comparison: None,
            has_visible_content: self.visible,
            complete,
            truncated,
        });
    }

    fn get_or_create(&mut self, key: u64, kind: PartKind) -> usize {
        if let Some(&idx) = self.blocks.get(&(kind, key)) {
            return idx;
        }
        let part_id = match kind {
            PartKind::Text => {
                let id = format!("text_{}", self.next_text);
                self.next_text += 1;
                id
            }
            PartKind::Reasoning => {
                let id = format!("reasoning_{}", self.next_reasoning);
                self.next_reasoning += 1;
                id
            }
            PartKind::ToolCall => {
                let id = format!("tool_{}", self.next_tool);
                self.next_tool += 1;
                id
            }
            PartKind::Provider => {
                let id = format!("provider_{}", self.next_provider);
                self.next_provider += 1;
                id
            }
        };
        let idx = self.order.len();
        self.order.push(BlockState {
            part_id,
            kind,
            text: String::new(),
            protocol: None,
            provider_data: None,
            call_id: None,
            started: false,
            ended: false,
            has_text: false,
        });
        self.blocks.insert((kind, key), idx);
        idx
    }

    fn start(&mut self, idx: usize, out: &mut Vec<ProtoEvent>) {
        let b = &mut self.order[idx];
        if b.started {
            return;
        }
        b.started = true;
        out.push(ProtoEvent::PartStart {
            part_id: b.part_id.clone(),
            kind: b.kind,
        });
    }

    fn end(&mut self, idx: usize, out: &mut Vec<ProtoEvent>) {
        let b = &mut self.order[idx];
        if !b.started || b.ended {
            return;
        }
        if b.kind != PartKind::ToolCall && !b.has_text && b.provider_data.is_none() {
            return;
        }
        b.ended = true;
        let part = match b.kind {
            PartKind::Text => CompletedPart::Text {
                part_id: b.part_id.clone(),
                text: b.text.clone(),
                provider_data: b.provider_data.clone(),
            },
            PartKind::Reasoning => CompletedPart::Reasoning {
                part_id: b.part_id.clone(),
                public_text: b.text.clone(),
                provider_data: b.provider_data.clone(),
            },
            PartKind::ToolCall => CompletedPart::ToolCall {
                tool_call_id: b.call_id.clone().unwrap_or_else(|| b.part_id.clone()),
                provider_data: b.provider_data.clone(),
            },
            PartKind::Provider => CompletedPart::Provider {
                part_id: b.part_id.clone(),
                protocol: b.protocol.clone().unwrap_or_default(),
                data: b.provider_data.clone().unwrap_or_default(),
            },
        };
        out.push(ProtoEvent::PartEnd {
            part_id: b.part_id.clone(),
            part,
        });
    }
}
