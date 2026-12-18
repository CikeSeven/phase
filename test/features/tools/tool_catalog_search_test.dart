import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/tools/tool_catalog_search.dart';
import 'package:phase/features/tools/tool_discovery_layers.dart';

ToolCatalogEntry _entry(
  String sourceId,
  String toolName, {
  String description = '',
  Map<String, dynamic>? schema,
}) => ToolCatalogEntry(
  sourceKind: 'mcp',
  sourceId: sourceId,
  sourceName: 'srv-$sourceId',
  domain: 'mcp',
  toolName: toolName,
  description: description,
  inputSchema:
      schema ??
      const {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '标识'},
          'limit': {'type': 'integer'},
        },
        'required': ['id'],
      },
  definitionRevision: 'rev-$sourceId-$toolName',
);

Map<String, dynamic> _largeSchema(int approxBytes, {int propCount = 4}) {
  final perProp = (approxBytes / propCount).ceil();
  final filler = 'x' * perProp;
  return {
    'type': 'object',
    'properties': {
      for (var i = 0; i < propCount; i++)
        'field_$i': {
          'type': 'object',
          'description': '大字段 $i $filler',
          'properties': {
            'nested': {'type': 'string', 'description': filler},
          },
        },
    },
    'required': ['field_0'],
  };
}

void main() {
  group('ToolCatalogSearchEngine', () {
    test('按相关性分级与 (sourceId, toolName) 确定性排序，默认返回精简摘要', () {
      final result = ToolCatalogSearchEngine.search(
        entries: [
          _entry('b', 'list_issues_helper', description: 'issue 管理'),
          _entry('a', 'issues', description: '精确命中'),
          _entry('c', 'issues_create', description: '前缀命中'),
          _entry('a', 'my_issues_tool', description: '包含命中'),
          _entry('a', 'unrelated', description: '仅描述含 issues'),
        ],
        query: 'issues',
      );

      expect(result.isError, isFalse);
      expect(result.totalMatches, 5);
      expect(
        [for (final item in result.items) item['toolName']],
        [
          'issues',
          'issues_create',
          'my_issues_tool',
          'list_issues_helper',
          'unrelated',
        ],
      );
      // 默认 includeSchema: false 不返回 inputSchema，仅返回参数名摘要
      for (final item in result.items) {
        expect(item['schemaStatus'], 'summary');
        expect(item.containsKey('inputSchema'), isFalse);
        expect(item['requiredParams'], ['id']);
        expect(item['paramNames'], ['id', 'limit']);
      }
    });

    test('展开模式受 24 KiB 软上限分页，游标严格前进不出现空页死循环', () {
      final entries = [
        for (var i = 0; i < 6; i++)
          _entry('s1', 'tool_$i', schema: _largeSchema(5000, propCount: 2)),
      ];

      final collected = <String>[];
      var offset = 0;
      var pages = 0;
      while (true) {
        pages++;
        expect(pages, lessThan(10));
        final page = ToolCatalogSearchEngine.search(
          entries: entries,
          includeSchema: true,
          offset: offset,
          limit: 20,
        );
        expect(page.items, isNotEmpty);
        for (final item in page.items) {
          expect(item['schemaStatus'], 'full');
          expect(item['inputSchema'], isA<Map>());
          collected.add(item['toolName'] as String);
        }
        if (!page.hasMore) break;
        expect(page.nextOffset, greaterThan(offset));
        offset = page.nextOffset!;
      }
      expect(collected, [for (var i = 0; i < 6; i++) 'tool_$i']);
      expect(pages, greaterThan(1));
    });

    test('24–64 KiB 单条超大 Schema 且在剩余预算 25% 内时单条独占完整返回', () {
      final entries = [
        _entry('s1', 'huge_30k', schema: _largeSchema(15000, propCount: 2)),
        _entry('s1', 'small_next'),
      ];
      final schemaBytes = utf8
          .encode(jsonEncode(entries.first.inputSchema))
          .length;
      expect(schemaBytes, greaterThan(24 * 1024));
      expect(schemaBytes, lessThan(64 * 1024));

      final page1 = ToolCatalogSearchEngine.search(
        entries: entries,
        includeSchema: true,
        remainingContextBudgetBytes: 256 * 1024,
      );
      expect(page1.isError, isFalse);
      expect(page1.oversizedSingleEntry, isTrue);
      expect(page1.items, hasLength(1));
      expect(page1.items.single['toolName'], 'huge_30k');
      expect(page1.items.single['schemaStatus'], 'full');
      expect(page1.items.single['inputSchema'], isA<Map>());
      expect(page1.hasMore, isTrue);
      expect(page1.nextOffset, 1);

      final page2 = ToolCatalogSearchEngine.search(
        entries: entries,
        includeSchema: true,
        offset: page1.nextOffset!,
        remainingContextBudgetBytes: 256 * 1024,
      );
      expect(page2.items.single['toolName'], 'small_next');
      expect(page2.hasMore, isFalse);
    });

    test('超过 64 KiB 的极端超大 Schema 返回结构化属性清单并支持 propertyPath 受控读取', () {
      final entries = [
        _entry('s1', 'giant_80k', schema: _largeSchema(40000, propCount: 4)),
        _entry('s1', 'next_tool'),
      ];
      final schemaBytes = utf8
          .encode(jsonEncode(entries.first.inputSchema))
          .length;
      expect(schemaBytes, greaterThan(64 * 1024));

      final page1 = ToolCatalogSearchEngine.search(
        entries: entries,
        includeSchema: true,
      );
      expect(page1.isError, isFalse);
      expect(page1.items, hasLength(1));
      expect(
        page1.items.single['schemaStatus'],
        'oversized_requires_scoped_read',
      );
      expect(page1.items.single.containsKey('inputSchema'), isFalse);
      expect(page1.items.single['propertySummaries'], hasLength(4));
      expect(page1.hasMore, isTrue);
      expect(page1.nextOffset, 1);

      // 按 propertyPath 受控读取单个属性完整定义
      final scoped = ToolCatalogSearchEngine.search(
        entries: entries,
        exactTool: 'giant_80k',
        propertyPath: 'field_0',
      );
      expect(scoped.isError, isFalse);
      expect(scoped.items, hasLength(1));
      expect(scoped.items.single['schemaStatus'], 'scoped_property');
      expect(scoped.items.single['propertyPath'], 'field_0');
      expect(scoped.items.single['propertyRequired'], isTrue);
      expect(scoped.items.single['propertySchema'], isA<Map>());
    });

    test('连降级项也超出剩余上下文预算时返回 schemaExceedsContextBudget 阻止无限重试', () {
      final entries = [
        _entry('s1', 'giant_80k', schema: _largeSchema(40000, propCount: 4)),
      ];
      final result = ToolCatalogSearchEngine.search(
        entries: entries,
        includeSchema: true,
        remainingContextBudgetBytes: 100,
      );
      expect(result.isError, isTrue);
      expect(result.errorCode, 'schemaExceedsContextBudget');
    });

    test('多词查询按命中词数降序召回高相关工具，且不因单泛词误召回无关项', () {
      final entries = [
        ToolCatalogEntry(
          sourceKind: 'builtIn',
          sourceId: 'builtIn',
          sourceName: '内置工具',
          domain: 'workspace',
          toolName: 'shell',
          description: '在工作区终端执行命令',
          inputSchema: const {'type': 'object', 'properties': {}},
          definitionRevision: 'r1',
          keywords: const ['终端', '命令行', '执行脚本', 'bash', '工作区文件与终端命令'],
        ),
        ToolCatalogEntry(
          sourceKind: 'builtIn',
          sourceId: 'builtIn',
          sourceName: '内置工具',
          domain: 'workspace',
          toolName: 'grep',
          description: '全文正则搜索工作区代码',
          inputSchema: const {'type': 'object', 'properties': {}},
          definitionRevision: 'r2',
          keywords: const ['搜索代码', '全文检索', 'grep', '工作区文件与终端命令'],
        ),
        ToolCatalogEntry(
          sourceKind: 'builtIn',
          sourceId: 'builtIn',
          sourceName: '内置工具',
          domain: 'device',
          toolName: 'root_display',
          description: '在 Root 虚拟屏上操作应用',
          inputSchema: const {'type': 'object', 'properties': {}},
          definitionRevision: 'r3',
          keywords: const ['root虚拟屏', '虚拟屏幕', 'Android 设备与应用操控'],
        ),
      ];

      final hit = ToolCatalogSearchEngine.search(
        entries: entries,
        query: '终端命令 shell 执行 搜索文件 grep',
      );
      expect(hit.totalMatches, 2);
      expect(
        [for (final item in hit.items) item['toolName']],
        ['shell', 'grep'],
      );

      // 不相关多词查询不会因 'play' 子串蹭中 root_display
      final miss = ToolCatalogSearchEngine.search(
        entries: entries,
        query: 'phase-ui play action state 动画 语法',
      );
      expect(miss.totalMatches, 0);
      expect(miss.items, isEmpty);

      // 搜“生成式 UI 组件规范”不会因过泛关键词误召回 Android 控件树工具 inspect_ui
      final inspectEntry = ToolCatalogEntry(
        sourceKind: 'builtIn',
        sourceId: 'builtIn',
        sourceName: '内置工具',
        domain: 'device',
        toolName: 'inspect_ui',
        description: '读取指定 packageName 的可见文字控件树 snapshot',
        inputSchema: const {'type': 'object', 'properties': {}},
        definitionRevision: 'r4',
        keywords: [
          ...ToolDiscoveryLayers.keywordsForBuiltIn('inspect_ui'),
          ToolDiscoveryLayers.domainLabel('device'),
        ],
      );
      final uiDocQuery = ToolCatalogSearchEngine.search(
        entries: [inspectEntry],
        query: '生成式 UI 组件规范 Segmented Slider Math',
      );
      expect(uiDocQuery.totalMatches, 0);
      expect(uiDocQuery.items, isEmpty);
    });
  });
}
