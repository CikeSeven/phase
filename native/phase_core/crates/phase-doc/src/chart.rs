//! Declarative Chart JSON + YAML parser and validator.
//!
//! Supports `line`, `bar`, `area`, `pie`, `donut`, `scatter`, and `radar` charts
//! in both canonical Phase format and common Chart.js / ECharts-style shorthand.

use crate::ir::{ChartPointIR, ChartSeriesIR, ChartType};
use serde_json::{Map, Value};

const MAX_SERIES: usize = 16;
const MAX_POINTS_PER_SERIES: usize = 2000;

#[derive(Debug, Clone, PartialEq)]
pub struct ParsedChart {
    pub chart_type: ChartType,
    pub title: Option<String>,
    pub x_label: Option<String>,
    pub y_label: Option<String>,
    pub categories: Vec<String>,
    pub series: Vec<ChartSeriesIR>,
}

/// Parses a JSON or lightweight YAML chart specification.
pub fn parse_chart_spec(raw: &str) -> Result<ParsedChart, String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err("图表定义为空".to_string());
    }
    let root = if trimmed.starts_with('{') || trimmed.starts_with('[') {
        serde_json::from_str::<Value>(trimmed).map_err(|e| format!("JSON 解析失败：{}", e))?
    } else {
        parse_simple_yaml(trimmed).map_err(|e| format!("YAML 解析失败：{}", e))?
    };

    let obj = root
        .as_object()
        .ok_or_else(|| "图表顶层必须是对象结构".to_string())?;

    let type_str = obj
        .get("type")
        .or_else(|| obj.get("chartType"))
        .or_else(|| obj.get("chart_type"))
        .and_then(|v| v.as_str())
        .unwrap_or("line")
        .trim()
        .to_ascii_lowercase();

    let chart_type = match type_str.as_str() {
        "line" => ChartType::Line,
        "bar" | "column" => ChartType::Bar,
        "area" => ChartType::Area,
        "pie" => ChartType::Pie,
        "donut" | "doughnut" | "ring" => ChartType::Donut,
        "scatter" => ChartType::Scatter,
        "radar" => ChartType::Radar,
        other => return Err(format!("不支持的图表类型：{}", other)),
    };

    let title = get_opt_str(obj, &["title", "name"]);
    let x_label = get_opt_str(obj, &["xLabel", "x_label", "xAxisLabel"])
        .or_else(|| nested_axis_label(obj, &["xAxis", "x_axis", "axes"]));
    let y_label = get_opt_str(obj, &["yLabel", "y_label", "yAxisLabel"])
        .or_else(|| nested_axis_label(obj, &["yAxis", "y_axis"]));

    let mut categories: Vec<String> = extract_string_array(
        obj.get("categories")
            .or_else(|| obj.get("labels"))
            .or_else(|| obj.get("x"))
            .or_else(|| {
                obj.get("xAxis")
                    .or_else(|| obj.get("x_axis"))
                    .and_then(|v| v.as_object())
                    .and_then(|a| a.get("categories").or_else(|| a.get("data")))
            }),
    );

    let mut series: Vec<ChartSeriesIR> = Vec::new();

    if let Some(arr) = obj
        .get("series")
        .or_else(|| obj.get("datasets"))
        .and_then(|v| v.as_array())
    {
        for (idx, item) in arr.iter().take(MAX_SERIES).enumerate() {
            let Some(s_obj) = item.as_object() else {
                continue;
            };
            let name = get_opt_str(s_obj, &["name", "label"]).unwrap_or_else(|| {
                format!("系列 {}", idx + 1)
            });
            let color_slot = (idx % 6) as u8;
            let raw_data = s_obj
                .get("values")
                .or_else(|| s_obj.get("data"))
                .or_else(|| s_obj.get("points"))
                .and_then(|v| v.as_array());
            let (values, points) = parse_series_data(raw_data, chart_type)?;
            if !values.is_empty() || !points.is_empty() {
                series.push(ChartSeriesIR {
                    name,
                    values,
                    points,
                    color_slot,
                });
            }
        }
    } else if let Some(data_arr) = obj.get("data").and_then(|v| v.as_array()) {
        // Shorthand: `data: [{"name": "A", "value": 42}, ...]` or `data: [1, 2, 3]`
        if data_arr.iter().all(|v| v.is_number()) {
            let values = parse_number_array(data_arr)?;
            if !values.is_empty() {
                series.push(ChartSeriesIR {
                    name: title.clone().unwrap_or_else(|| "数据".to_string()),
                    values,
                    points: Vec::new(),
                    color_slot: 0,
                });
            }
        } else {
            let mut values = Vec::new();
            let mut points = Vec::new();
            let mut derived_cats = Vec::new();
            for item in data_arr.iter().take(MAX_POINTS_PER_SERIES) {
                let Some(m) = item.as_object() else { continue };
                if chart_type == ChartType::Scatter {
                    if let (Some(x), Some(y)) = (
                        m.get("x").and_then(as_finite_f64),
                        m.get("y").and_then(as_finite_f64),
                    ) {
                        points.push(ChartPointIR {
                            x,
                            y,
                            label: get_opt_str(m, &["label", "name"]),
                        });
                    }
                } else if let Some(v) = m
                    .get("value")
                    .or_else(|| m.get("y"))
                    .and_then(as_finite_f64)
                {
                    values.push(v);
                    derived_cats.push(
                        get_opt_str(m, &["name", "label", "x", "category"])
                            .unwrap_or_else(|| format!("{}", values.len())),
                    );
                }
            }
            if categories.is_empty() && !derived_cats.is_empty() {
                categories = derived_cats;
            }
            if !values.is_empty() || !points.is_empty() {
                series.push(ChartSeriesIR {
                    name: title.clone().unwrap_or_else(|| "数据".to_string()),
                    values,
                    points,
                    color_slot: 0,
                });
            }
        }
    }

    if series.is_empty() {
        return Err("图表缺少有效的数据系列".to_string());
    }

    // Ensure categories exist for non-scatter charts.
    if chart_type != ChartType::Scatter && categories.is_empty() {
        let max_len = series.iter().map(|s| s.values.len()).max().unwrap_or(0);
        categories = (1..=max_len).map(|i| i.to_string()).collect();
    }

    Ok(ParsedChart {
        chart_type,
        title,
        x_label,
        y_label,
        categories,
        series,
    })
}

fn parse_series_data(
    raw: Option<&Vec<Value>>,
    chart_type: ChartType,
) -> Result<(Vec<f64>, Vec<ChartPointIR>), String> {
    let Some(arr) = raw else {
        return Ok((Vec::new(), Vec::new()));
    };
    let mut values = Vec::new();
    let mut points = Vec::new();
    for (idx, item) in arr.iter().take(MAX_POINTS_PER_SERIES).enumerate() {
        if let Some(n) = as_finite_f64(item) {
            if chart_type == ChartType::Scatter {
                points.push(ChartPointIR {
                    x: idx as f64,
                    y: n,
                    label: None,
                });
            } else {
                values.push(n);
            }
        } else if let Some(pair) = item.as_array() {
            if pair.len() >= 2 {
                if let (Some(x), Some(y)) = (as_finite_f64(&pair[0]), as_finite_f64(&pair[1])) {
                    points.push(ChartPointIR { x, y, label: None });
                }
            }
        } else if let Some(m) = item.as_object() {
            if let (Some(x), Some(y)) = (
                m.get("x").and_then(as_finite_f64),
                m.get("y").and_then(as_finite_f64),
            ) {
                points.push(ChartPointIR {
                    x,
                    y,
                    label: get_opt_str(m, &["label", "name"]),
                });
            } else if let Some(v) = m
                .get("value")
                .or_else(|| m.get("y"))
                .and_then(as_finite_f64)
            {
                values.push(v);
            }
        }
    }
    Ok((values, points))
}

fn parse_number_array(arr: &[Value]) -> Result<Vec<f64>, String> {
    let mut out = Vec::with_capacity(arr.len().min(MAX_POINTS_PER_SERIES));
    for v in arr.iter().take(MAX_POINTS_PER_SERIES) {
        if let Some(n) = as_finite_f64(v) {
            out.push(n);
        } else {
            return Err("包含非有限数值".to_string());
        }
    }
    Ok(out)
}

fn as_finite_f64(v: &Value) -> Option<f64> {
    let n = v.as_f64()?;
    if n.is_finite() { Some(n) } else { None }
}

fn get_opt_str(obj: &Map<String, Value>, keys: &[&str]) -> Option<String> {
    for &k in keys {
        if let Some(s) = obj.get(k).and_then(|v| v.as_str()) {
            let trimmed = s.trim();
            if !trimmed.is_empty() {
                return Some(trimmed.to_string());
            }
        }
    }
    None
}

fn nested_axis_label(obj: &Map<String, Value>, keys: &[&str]) -> Option<String> {
    for &k in keys {
        if let Some(m) = obj.get(k).and_then(|v| v.as_object()) {
            if let Some(s) = get_opt_str(m, &["label", "title", "name"]) {
                return Some(s);
            }
        }
    }
    None
}

fn extract_string_array(val: Option<&Value>) -> Vec<String> {
    let Some(arr) = val.and_then(|v| v.as_array()) else {
        return Vec::new();
    };
    arr.iter()
        .take(MAX_POINTS_PER_SERIES)
        .filter_map(|v| match v {
            Value::String(s) => Some(s.clone()),
            Value::Number(n) => Some(n.to_string()),
            _ => None,
        })
        .collect()
}

/// Lightweight YAML subset parser covering maps, lists, flow arrays/objects, and scalars.
/// Zero external crate bloat and predictable linear performance.
pub fn parse_simple_yaml(input: &str) -> Result<Value, String> {
    let lines: Vec<(usize, &str)> = input
        .lines()
        .filter_map(|raw| {
            let trimmed_end = raw.trim_end();
            let trimmed = trimmed_end.trim_start();
            if trimmed.is_empty() || trimmed.starts_with('#') {
                return None;
            }
            let indent = trimmed_end.len() - trimmed.len();
            Some((indent, trimmed))
        })
        .collect();
    if lines.is_empty() {
        return Err("内容为空".to_string());
    }
    let mut pos = 0;
    parse_yaml_node(&lines, &mut pos, lines[0].0)
}

fn parse_yaml_node(
    lines: &[(usize, &str)],
    pos: &mut usize,
    base_indent: usize,
) -> Result<Value, String> {
    if *pos >= lines.len() {
        return Ok(Value::Null);
    }
    if lines[*pos].1.starts_with("- ") || lines[*pos].1 == "-" {
        parse_yaml_seq(lines, pos, base_indent)
    } else {
        parse_yaml_map(lines, pos, base_indent)
    }
}

fn parse_yaml_seq(
    lines: &[(usize, &str)],
    pos: &mut usize,
    base_indent: usize,
) -> Result<Value, String> {
    let mut arr = Vec::new();
    while *pos < lines.len() {
        let (indent, text) = lines[*pos];
        if indent < base_indent {
            break;
        }
        if indent != base_indent || !(text.starts_with("- ") || text == "-") {
            break;
        }
        let rest = if text == "-" { "" } else { text[2..].trim() };
        *pos += 1;
        if rest.is_empty() {
            if *pos < lines.len() && lines[*pos].0 > indent {
                let next_indent = lines[*pos].0;
                arr.push(parse_yaml_node(lines, pos, next_indent)?);
            } else {
                arr.push(Value::Null);
            }
        } else if let Some((k, v)) = split_yaml_kv(rest) {
            let mut map = Map::new();
            let val = if v.is_empty() {
                if *pos < lines.len() && lines[*pos].0 > indent {
                    let child_indent = lines[*pos].0;
                    parse_yaml_node(lines, pos, child_indent)?
                } else {
                    Value::Null
                }
            } else {
                parse_yaml_scalar_or_flow(v)?
            };
            map.insert(k.to_string(), val);
            // Collect subsequent indented keys belonging to this sequence item's map.
            if *pos < lines.len() && lines[*pos].0 > indent {
                let item_indent = lines[*pos].0;
                if let Value::Object(extra) = parse_yaml_map(lines, pos, item_indent)? {
                    for (ek, ev) in extra {
                        map.insert(ek, ev);
                    }
                }
            }
            arr.push(Value::Object(map));
        } else {
            arr.push(parse_yaml_scalar_or_flow(rest)?);
        }
    }
    Ok(Value::Array(arr))
}

fn parse_yaml_map(
    lines: &[(usize, &str)],
    pos: &mut usize,
    base_indent: usize,
) -> Result<Value, String> {
    let mut map = Map::new();
    while *pos < lines.len() {
        let (indent, text) = lines[*pos];
        if indent < base_indent {
            break;
        }
        if indent != base_indent {
            break;
        }
        let Some((key, rest)) = split_yaml_kv(text) else {
            return Err(format!("无法解析键值对：{}", text));
        };
        *pos += 1;
        let value = if rest.is_empty() {
            if *pos < lines.len() && lines[*pos].0 > indent {
                let child_indent = lines[*pos].0;
                parse_yaml_node(lines, pos, child_indent)?
            } else {
                Value::Null
            }
        } else {
            parse_yaml_scalar_or_flow(rest)?
        };
        map.insert(key.to_string(), value);
    }
    Ok(Value::Object(map))
}

fn split_yaml_kv(text: &str) -> Option<(&str, &str)> {
    let mut in_single = false;
    let mut in_double = false;
    let bytes = text.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        match b {
            b'\'' if !in_double => in_single = !in_single,
            b'"' if !in_single => in_double = !in_double,
            b':' if !in_single && !in_double => {
                if i + 1 == bytes.len() || bytes[i + 1].is_ascii_whitespace() {
                    let key = text[..i].trim().trim_matches(['"', '\'']);
                    let val = text[i + 1..].trim();
                    if !key.is_empty() {
                        return Some((key, val));
                    }
                }
            }
            _ => {}
        }
    }
    None
}

fn parse_yaml_scalar_or_flow(s: &str) -> Result<Value, String> {
    let trimmed = strip_inline_yaml_comment(s).trim();
    if trimmed.starts_with('[') && trimmed.ends_with(']') {
        let inner = trimmed[1..trimmed.len() - 1].trim();
        if inner.is_empty() {
            return Ok(Value::Array(Vec::new()));
        }
        let items = split_flow_items(inner)?;
        let mut out = Vec::with_capacity(items.len());
        for item in items {
            out.push(parse_yaml_scalar_or_flow(item)?);
        }
        return Ok(Value::Array(out));
    }
    if trimmed.starts_with('{') && trimmed.ends_with('}') {
        if let Ok(v) = serde_json::from_str::<Value>(trimmed) {
            return Ok(v);
        }
        let inner = trimmed[1..trimmed.len() - 1].trim();
        let mut map = Map::new();
        if !inner.is_empty() {
            for item in split_flow_items(inner)? {
                let (k, v) =
                    split_yaml_kv(item).ok_or_else(|| format!("无效流式对象项：{}", item))?;
                map.insert(k.to_string(), parse_yaml_scalar_or_flow(v)?);
            }
        }
        return Ok(Value::Object(map));
    }
    if (trimmed.starts_with('"') && trimmed.ends_with('"') && trimmed.len() >= 2)
        || (trimmed.starts_with('\'') && trimmed.ends_with('\'') && trimmed.len() >= 2)
    {
        return Ok(Value::String(trimmed[1..trimmed.len() - 1].to_string()));
    }
    if trimmed.eq_ignore_ascii_case("true") {
        return Ok(Value::Bool(true));
    }
    if trimmed.eq_ignore_ascii_case("false") {
        return Ok(Value::Bool(false));
    }
    if trimmed.eq_ignore_ascii_case("null") || trimmed == "~" {
        return Ok(Value::Null);
    }
    if let Ok(i) = trimmed.parse::<i64>() {
        return Ok(Value::Number(i.into()));
    }
    if let Ok(f) = trimmed.parse::<f64>() {
        if let Some(n) = serde_json::Number::from_f64(f) {
            return Ok(Value::Number(n));
        }
    }
    Ok(Value::String(trimmed.to_string()))
}

fn strip_inline_yaml_comment(s: &str) -> &str {
    let mut in_single = false;
    let mut in_double = false;
    let bytes = s.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        match b {
            b'\'' if !in_double => in_single = !in_single,
            b'"' if !in_single => in_double = !in_double,
            b'#' if !in_single && !in_double && (i == 0 || bytes[i - 1].is_ascii_whitespace()) => {
                return &s[..i];
            }
            _ => {}
        }
    }
    s
}

fn split_flow_items(s: &str) -> Result<Vec<&str>, String> {
    let mut out = Vec::new();
    let mut depth = 0i32;
    let mut in_single = false;
    let mut in_double = false;
    let mut start = 0usize;
    for (i, ch) in s.char_indices() {
        match ch {
            '\'' if !in_double => in_single = !in_single,
            '"' if !in_single => in_double = !in_double,
            '[' | '{' if !in_single && !in_double => depth += 1,
            ']' | '}' if !in_single && !in_double => depth -= 1,
            ',' if !in_single && !in_double && depth == 0 => {
                out.push(s[start..i].trim());
                start = i + 1;
            }
            _ => {}
        }
    }
    if depth != 0 {
        return Err("括号未闭合".to_string());
    }
    let tail = s[start..].trim();
    if !tail.is_empty() {
        out.push(tail);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_json_and_yaml_charts() {
        let json = r#"{"type":"bar","title":"延迟对比","categories":["旧版","新版"],"series":[{"name":"P99","values":[82.5,4.1]}]}"#;
        let c = parse_chart_spec(json).expect("json chart");
        assert_eq!(c.chart_type, ChartType::Bar);
        assert_eq!(c.categories, vec!["旧版", "新版"]);
        assert_eq!(c.series[0].values, vec![82.5, 4.1]);

        let yaml = "type: line\ntitle: FPS 趋势\ncategories: [1s, 2s, 3s]\nseries:\n  - name: 帧率\n    values: [118, 120, 119]\n";
        let cy = parse_chart_spec(yaml).expect("yaml chart");
        assert_eq!(cy.chart_type, ChartType::Line);
        assert_eq!(cy.title.as_deref(), Some("FPS 趋势"));
        assert_eq!(cy.series[0].values, vec![118.0, 120.0, 119.0]);
    }

    #[test]
    fn parses_pie_shorthand_and_scatter() {
        let pie = r#"{"type":"donut","data":[{"name":"Dart","value":60},{"name":"Rust","value":40}]}"#;
        let p = parse_chart_spec(pie).expect("pie");
        assert_eq!(p.chart_type, ChartType::Donut);
        assert_eq!(p.categories, vec!["Dart", "Rust"]);
        assert_eq!(p.series[0].values, vec![60.0, 40.0]);

        let scatter = r#"{"type":"scatter","series":[{"name":"S","points":[{"x":1,"y":2},{"x":3,"y":5}]}]}"#;
        let sc = parse_chart_spec(scatter).expect("scatter");
        assert_eq!(sc.series[0].points.len(), 2);
    }
}
