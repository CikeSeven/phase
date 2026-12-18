/// 统一工具发现与暴露策略（覆盖内置工具与 MCP 服务）。
enum ToolDiscoveryStrategy {
  /// 自动：按有效上下文窗口与工具 Schema 体积占比动态选择 `hybrid` 或 `direct`。
  auto,

  /// 混合发现：T1 常驻高频直连 + T2 场景晋升 + T3 低频内置/MCP 通过 `tool_search` 按需发现。
  hybrid,

  /// 仅 MCP 代理：内置工具全量直连，MCP 工具经代理按需发现。
  mcpProxyOnly,

  /// 全量直连：全部可用内置工具与 MCP 工具首轮直连，零发现轮次。
  direct,
}

ToolDiscoveryStrategy toolDiscoveryStrategyFromName(String? name) =>
    switch (name) {
      'hybrid' => ToolDiscoveryStrategy.hybrid,
      'mcpProxyOnly' => ToolDiscoveryStrategy.mcpProxyOnly,
      'direct' => ToolDiscoveryStrategy.direct,
      _ => ToolDiscoveryStrategy.auto,
    };

extension ToolDiscoveryStrategyPresentation on ToolDiscoveryStrategy {
  String get label => switch (this) {
    ToolDiscoveryStrategy.auto => '自动',
    ToolDiscoveryStrategy.hybrid => '混合按需发现',
    ToolDiscoveryStrategy.mcpProxyOnly => '仅 MCP 代理',
    ToolDiscoveryStrategy.direct => '全部直连',
  };

  String get description => switch (this) {
    ToolDiscoveryStrategy.auto => '按上下文窗口与工具体积自动在混合发现与直连间切换',
    ToolDiscoveryStrategy.hybrid => '高频工具常驻直连，低频内置与 MCP 工具按需发现',
    ToolDiscoveryStrategy.mcpProxyOnly => '内置工具全量直连，MCP 工具按需搜索后调用',
    ToolDiscoveryStrategy.direct => '所有已授权工具首轮全量下发，适合极少工具或弱发现模型',
  };
}
