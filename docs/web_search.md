# 网页搜索与读取

更新：2026-12-18

本功能由两条互补通道组成：
1. **供应商级原生搜索**（`设置 → 服务商与模型` 列表一键开关及服务商编辑页「原生搜索」分区）：针对支持原生联网搜索的服务商或中转站（Codex Responses、DeepSeek Search API、Anthropic / DeepSeek Messages、Gemini、OpenRouter、阿里云百炼 / Qwen、智谱 GLM、Moonshot Kimi、xAI Grok、火山方舟、OpenAI Chat、Perplexity 等），开启后直接替换应用内置 `web_search` 工具（`web_fetch` 按需保留）。
2. **独立网页搜索服务**（`设置 → 网页搜索`）：作为跨模型通用搜索后端，支持新增、编辑、停用、选择与删除。表单暂存修改，仅保存时提交；「测试连接」使用当前草稿发起小查询，可停止，不保存草稿或密钥。

## 供应商级原生搜索

每个服务商配置均持有非敏感的 `ProviderGatewayConfig.nativeSearch`（随 `RunConnection.gatewayConfig` 冻结到运行快照），列表行直接提供开关；未知自定义 OpenAI 兼容网关开启时弹出选择具体的搜索协议。

| 策略 | 适用协议 / 服务商 | 请求方式 | 结果呈现 |
|---|---|---|---|
| `openaiResponses` | OpenAI Responses / Codex 中转站 | `tools: [{"type": "web_search", "external_web_access": ..., "search_context_size": ...}]`（支持 `live` / `cached` / `indexed` / `minimal`） | 实时解析 `web_search_call`（search / open_page / find_in_page）与 `url_citation`，以巧月原生搜索卡片渲染 |
| `codexStandaloneSearch` | Codex 中转站（独立搜索端点） | 保留 `web_search` 工具名，直接调用 `POST {baseUrl}/alpha/search` 并复用当前服务商凭据 | 复用 `WebToolResultView` 卡片渲染 |
| `deepseekSearchApi` | DeepSeek 官方与兼容中转 | 保留 `web_search` 工具名，直连 `POST {origin}/v1/tools/search`（5 QPS 限流，零额外模型 token） | 复用 `WebToolResultView` 卡片渲染 |
| `anthropicWebSearch` | Anthropic Claude / DeepSeek `/anthropic` | `tools` 追加 `{"type": "web_search_20250305", "name": "web_search", "max_uses": N}`（保留自定义工具尾部缓存断点，支持 `pause_turn`） | 实时解析 `server_tool_use`、`web_search_tool_result` 与 `citations_delta` |
| `googleSearch` | Google Gemini | `tools` 追加 `{"google_search": {}}` | 解析 `groundingMetadata`（`webSearchQueries` 与 `groundingChunks`） |
| `openRouterWeb` | OpenRouter | `plugins: [{"id": "web", "max_results": N}]` | 解析 `annotations`（`url_citation`） |
| `qwenEnableSearch` | 阿里云百炼 / Qwen | `enable_search: true` + `search_options`（`enable_source: true`、可选 `turbo`/`max`/`agent`） | 解析 `search_info.search_results` |
| `zhipuWebSearch` | 智谱 GLM / Z.AI | `tools` 追加 `{"type": "web_search", "web_search": {"enable": true, "search_result": true}}` | 解析响应顶层 `web_search` 来源数组 |
| `moonshotBuiltinSearch` | Moonshot / Kimi | `tools` 声明 `builtin_function: "$web_search"`，客户端原样回传 `role: "tool", name: "$web_search"` | 结构化巧月工具卡片呈现（禁止原始 JSON 兜底） |
| `xaiLiveSearch` | xAI Grok | Responses 注入 `web_search`（可选 `x_search`）；Completions 注入 `search_parameters` | 解析 `web_search_call` / `url_citation` / `citations` |
| `volcengineWebSearch` | 火山方舟 / 豆包 | Responses 注入 `web_search`；Completions 注入 `web_search_options: {"enable": true}` | 解析 `web_search_call` / `url_citation` / `annotations` |
| `openaiChatWebSearch` | OpenAI Chat 搜索模型 | `web_search_options`（可选 `search_context_size`） | 解析 `annotations`（`url_citation`） |
| `providerBuiltin` | 服务端默认自带联网（如 Perplexity） | 不额外注入参数，仅移除内置 `web_search` | 解析 `search_results` / `citations` |

服务端回合内原生搜索过程与引用来源归一化存储于 `ProviderPart`（`data.kind == "native_web_search"`），在 Dart 与 Rust `phase-net` 两侧保持 1:1 解码一致，不进入 `ToolCallPart` 历史配对，确保跨轮与跨模型切换历史始终合法；摘要压缩与标题生成请求不注入原生搜索参数。

## 独立搜索服务与接口（13 个提供方）

| 提供方 | 默认接口基址 | 凭据要求 | 查询方式 |
|---|---|---|---|
| DuckDuckGo | `https://html.duckduckgo.com` | 无需密钥 | HTML 搜索（`/html/`），验证码或未知页面明确失败 |
| Bing | `https://www.bing.com` | 无需密钥 | HTML 搜索（`/search`），支持语言参数 |
| DeepSeek Search API | `https://api.deepseek.com/v1/tools` | 需要 API Key | 直连 `POST /search`（5 QPS 限流，零额外模型 token） |
| DeepSeek (Messages) | `https://api.deepseek.com/anthropic/v1` | 需要 API Key | 辅助 Messages 请求与 `web_search_20250305`（禁用思考、默认模型 `deepseek-v4-flash`） |
| Codex Search API | `https://api.openai.com/v1` | 需要 API Key | 独立搜索端点 `POST /alpha/search`（默认模型 `gpt-5.4`） |
| Exa | `https://api.exa.ai` | 需要 API Key | `/search`，支持自动、关键词与语义模式 |
| Brave Search | `https://api.search.brave.com/res/v1` | 需要 API Key | `/web/search`，支持国家与语言设置 |
| Tavily | `https://api.tavily.com` | 需要 API Key | `/search`，支持标准与深入搜索 |
| Perplexity | `https://api.perplexity.ai` | 需要 API Key | `/chat/completions`（默认模型 `sonar`），返回答案与结构化来源 |
| SearXNG | 用户配置 | 可选 Bearer 令牌 | 实例 `/search?format=json`，可配引擎与语言 |
| 博查 (Bocha) | `https://api.bochaai.com/v1` | 需要 API Key | `/web-search`，返回网页摘要与来源列表 |
| Serper (Google) | `https://google.serper.dev` | 需要 API Key | `/search`（`X-API-KEY`），支持语言/地区参数 |
| Jina Search | `https://s.jina.ai` | 可选 Bearer 令牌 | `GET /<query>` 返回 JSON 结构化结果 |

搜索服务由用户显式选择，不因失败自动切换后端。DeepSeek (Messages) 与 Perplexity 搜索产生独立模型请求，与当前聊天协议或模型无关。缺少密钥、服务停用、格式异常、额度不足或网络失败均返回明确失败，不伪装为空结果。

## 模型工具

- `web_search({"queries":["关键词"]})`：接收 1 至配置上限个查询，在派发前完整校验；完全相同的查询去重后只执行一次。不同查询并发执行，按排名轮询合并、按 URL 去重后应用总来源上限。任意查询失败即取消其余查询，等待结算并返回首个失败，不混入残缺批次。
- `web_fetch({"url":"https://…"})`：匿名读取 HTML、纯文本、JSON、XML 与可提取文本的 PDF。HTML 清理脚本、隐藏元素与表单后转为可读 Markdown（不执行 JS）；PDF 经 Rust `phase-tools`（`PhaseToolsClient.extractDocument`）提取，最多 100 页。非 2xx 响应保留状态与正文但工具结果记为失败。

网页读取为静态提取，不执行登录、客户端 JS 或 OCR；未知字符编码明确失败。结果以结构化 JSON 写入工具记录，包含来源 URL、可选标题/摘录/发布日期、答案与截断标志；`retrievedAt` 表示本机检索时间。回答引用网页内容时以 Markdown 链接标注 URL 来源；工具卡片直接渲染已保存的结构化来源，外部打开仅接受不含内嵌凭据的 HTTP(S) URI。

## 上限、取消与权限

默认每次调用最多 4 个查询、8 个来源；搜索期限 60 秒、读取期限 30 秒、网页正文上限 40000 字符，均可在设置页调整。单次网络响应上限 2 MiB；完整工具 JSON 上限 48 KiB（按合法 Unicode 边界截断并保留有效 JSON 与截断标注）。DeepSeek 原生搜索另设每查询 token 预算与服务端搜索次数上限。

期限涵盖凭据读取、DNS、请求与响应正文。用户停止沿工具、仓储、请求作用域与底层网络连接传递。搜索与读取属宿主只读工具，审批与放行模式均默认允许，同时受显式工具规则与服务撤权检查约束。

## 凭据与运行快照

API Key 仅经 `SecureKeyStorage` 的 `web_search_secret_` 命名空间存取；普通配置与运行快照只存版本引用。修改密钥创建新引用，旧运行保持原连接与原引用；清除密钥、停用或删除服务阻止后续调用。删除先标撤权再清理全部历史密钥引用，失败可重试；保存失败回滚新凭据。

提供方请求禁止自动重定向，不记录含 URL、请求头或正文的日志。`web_fetch` 每跳校验 HTTP(S) URL 并拒绝内嵌凭据，按默认网络连接与系统/环境代理配置发起请求（不限制公网/私网地址范围），TLS 正常校验 hostname；重定向重新校验 URL，最多 5 次且不转发 Cookie 或鉴权头。

## 代码位置

- [web_search_settings.dart](../lib/data/models/web_search_settings.dart)、[web_search_result.dart](../lib/data/models/web_search_result.dart)：非敏感配置与结果模型。
- [web_search_repository.dart](../lib/data/repositories/web_search_repository.dart)：配置提交、凭据引用、多查询编排与撤权。
- [web_search/](../lib/data/datasources/remote/web_search/)、[web_fetch_client.dart](../lib/data/datasources/remote/web_fetch_client.dart)、[web_page_text.dart](../lib/data/datasources/remote/web_page_text.dart)：提供方实现、网页读取与正文抽取。
- [features/web_search/](../lib/features/web_search/)：Riverpod 状态、设置表单、模型工具与卡片展示。
- `RunConfiguration.webSearch`：运行创建时固定搜索配置快照。
