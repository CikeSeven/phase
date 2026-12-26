import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_source.dart';
import '../browser/browser_tool.dart';
import 'ask_question_presentation.dart';
import 'ask_question_tool.dart';
import 'browser_tool_presentation.dart';
import 'extension_tool_presentation.dart';
import 'media_generation_presentation.dart';
import 'subagent_tool_presentation.dart';
import 'tool_builtin_panels.dart';
import 'tool_output_presentation.dart';
import 'tool_ui_spec_panel.dart';
import '../../core/widgets/icons/icons.dart';

/// 权限模式对应的语义图标：输入栏按钮、浮层菜单与设置项共用同一映射。
QiaoyueIconData permissionModeIcon(PermissionMode mode) => switch (mode) {
  PermissionMode.basic => QiaoyueIcons.approve,
  PermissionMode.fullAccess => QiaoyueIcons.fullAccess,
};

/// 工具与状态的展示信息：图标、文案、色调。
///
/// 工具卡片、确认面板与执行记录页共用它，避免各写一份状态文案。
class ToolPresentation {
  const ToolPresentation._();

  static String actionLabel(String toolName, String action) =>
      virtualDisplayTools.contains(toolName)
      ? switch (action) {
          'launch' => '启动应用',
          'capture' => '截图观察',
          'tap' => '点击',
          'swipe' => '滑动',
          'key' => '按键',
          'text' => '输入文本',
          'close' => '关闭虚拟屏',
          _ => action,
        }
      : toolName == 'http_request'
      ? action
      : toolName == 'browser'
      ? browserActionLabel(action)
      : toolLabel(toolName);

  static QiaoyueIconData icon(String toolName) => switch (toolName) {
    'read_memory' => QiaoyueIcons.memory,
    'read_history' => QiaoyueIcons.history,
    'search_history' => QiaoyueIcons.search,
    'read_conversation' => QiaoyueIcons.conversation,
    'write_memory' => QiaoyueIcons.memoryWrite,
    'update_memory' => QiaoyueIcons.edit,
    'delete_memory' => QiaoyueIcons.delete,
    'wait_for_user' => QiaoyueIcons.waitForUser,
    'ask_question' => QiaoyueIcons.askQuestion,
    'system_info' => QiaoyueIcons.localTime,
    'read_file' => QiaoyueIcons.fileText,
    'video_metadata' => QiaoyueIcons.fileVideo,
    'video_read' => QiaoyueIcons.preview,
    'grep' || 'find' => QiaoyueIcons.grepSearch,
    'web_search' || r'$web_search' => QiaoyueIcons.webSearch,
    'web_fetch' => QiaoyueIcons.webFetch,
    'browser' => QiaoyueIcons.browser,
    'generate_image' => QiaoyueIcons.image,
    'generate_video' => QiaoyueIcons.video,
    'shell' || 'android_shell' => QiaoyueIcons.terminal,
    'task_list' => QiaoyueIcons.checklist,
    'task_output' => QiaoyueIcons.logs,
    'task_stop' => QiaoyueIcons.stop,
    'install_packages' => QiaoyueIcons.install,
    'read_skill' => QiaoyueIcons.skillOpen,
    'read_ui_spec' => QiaoyueIcons.widget,
    'manage_skill' => QiaoyueIcons.skill,
    'manage_mcp' => QiaoyueIcons.mcp,
    'tool_search' => QiaoyueIcons.toolSearch,
    'mcp_search' => QiaoyueIcons.mcpSearch,
    'mcp_call' => QiaoyueIcons.mcpCall,
    'mcp_resource' => QiaoyueIcons.database,
    'mcp_prompt' => QiaoyueIcons.prompt,
    'delegate_task' => QiaoyueIcons.subagent,
    'write_file' => QiaoyueIcons.fileWrite,
    'edit_file' => QiaoyueIcons.fileEdit,
    'list_files' => QiaoyueIcons.workspace,
    'http_request' => QiaoyueIcons.httpRequest,
    'list_apps' => QiaoyueIcons.listApps,
    'open_app' => QiaoyueIcons.openApp,
    'inspect_ui' => QiaoyueIcons.inspectUI,
    'click_node' => QiaoyueIcons.tap,
    'scroll' => QiaoyueIcons.scroll,
    'input_text' => QiaoyueIcons.keyboard,
    'capture_screen' => QiaoyueIcons.captureScreen,
    'shizuku_display' || 'root_display' => QiaoyueIcons.virtualDisplay,
    'root_device' => QiaoyueIcons.root,
    'perform_gestures' => QiaoyueIcons.gesture,
    _ => QiaoyueIcons.tool,
  };

  static String recordLabel(ToolCallRecord record) {
    if (record.source?.kind == ToolSourceKind.mcp) {
      return record.target ?? record.source!.originalName;
    }
    if (record.toolName == 'task_output') {
      final isWaiting =
          isInFlight(record.status) &&
          (record.arguments['waitMs'] as num? ?? 0) > 0;
      return isWaiting ? '正在等待后台任务' : '后台任务完成';
    }
    if (record.toolName == 'shell' &&
        (record.arguments['yieldMs'] as num? ?? 0) > 0) {
      final isWaiting = isInFlight(record.status);
      return isWaiting ? '正在等待后台任务' : '后台任务完成';
    }
    if (record.toolName == 'browser') {
      return browserToolRecordLabel(record);
    }
    if (record.toolName == 'delegate_task') {
      return subagentToolRecordLabel(record);
    }
    if (record.toolName == AskQuestionTool.toolName) {
      return askQuestionToolRecordLabel(record);
    }
    if (isMediaGenerationToolName(record.toolName)) {
      return mediaGenerationRecordLabel(record);
    }
    if (extensionToolRecordLabel(record) case final String label) {
      return label;
    }
    return toolLabel(record.toolName);
  }

  static String recordChannelLabel(ToolCallRecord record) =>
      record.source?.kind == ToolSourceKind.mcp
      ? 'MCP 服务'
      : channelLabel(record.channel);

  static String toolLabel(String toolName) => switch (toolName) {
    'read_memory' => '检索记忆',
    'read_history' => '读取历史详情',
    'search_history' => '搜索历史会话',
    'read_conversation' => '回读历史会话',
    'write_memory' => '保存记忆',
    'update_memory' => '更新记忆',
    'delete_memory' => '删除记忆',
    'wait_for_user' => '等待用户操作',
    'ask_question' => '询问用户',
    'system_info' => '时间与时区',
    'read_file' => '读取文件',
    'video_metadata' => '视频信息',
    'video_read' => '读取视频',
    'read_skill' => '读取 Skill',
    'read_ui_spec' => '读取界面规范',
    'manage_skill' => '管理 Skill',
    'manage_mcp' => '管理 MCP',
    'tool_search' => '发现工具',
    'mcp_search' => '搜索 MCP 工具',
    'mcp_call' => '调用 MCP 工具',
    'mcp_resource' => 'MCP 资源',
    'mcp_prompt' => 'MCP 提示词',
    'delegate_task' => '委派子任务',
    'shell' => '执行命令',
    'android_shell' => 'Android Shell',
    'task_list' => '查看后台任务',
    'task_output' => '后台任务完成',
    'task_stop' => '停止后台任务',
    'install_packages' => '安装依赖',
    'write_file' => '写入文件',
    'edit_file' => '编辑文件',
    'list_files' => '列出文件',
    'grep' => '搜索文件内容',
    'find' => '查找文件',
    'http_request' => 'HTTP 请求',
    'web_search' => '搜索网页',
    r'$web_search' => '原生搜索',
    'web_fetch' => '读取网页',
    'browser' => '内置浏览器',
    'generate_image' => '生成图片',
    'generate_video' => '生成视频',
    'inspect_ui' => '读取界面控件',
    'list_apps' => '获取应用列表',
    'open_app' => '打开应用',
    'click_node' => '点击控件',
    'scroll' => '滚动界面',
    'input_text' => '输入文本',
    'capture_screen' => '截图观察',
    'shizuku_display' => '控制虚拟屏',
    'root_display' => '控制 Root 虚拟屏',
    'root_device' => 'Root 设备操作',
    'perform_gestures' => '执行手势组合',
    _ => toolName,
  };

  /// 状态文案区分执行阶段与终态，不用“处理中”混淆成功和失败。
  static String statusLabel(ToolCallStatus status) => switch (status) {
    ToolCallStatus.prepared => '准备中',
    ToolCallStatus.awaitingConfirmation => '等你确认',
    ToolCallStatus.executing => '运行中',
    ToolCallStatus.succeeded => '已完成',
    ToolCallStatus.failed => '已失败',
    ToolCallStatus.rejected => '已拒绝',
    ToolCallStatus.cancelled => '已取消',
  };

  static Color statusColor(BuildContext context, ToolCallStatus status) {
    final qy = context.qy;
    return switch (status) {
      ToolCallStatus.succeeded => qy.ink2,
      ToolCallStatus.failed => qy.err,
      ToolCallStatus.rejected || ToolCallStatus.cancelled => qy.ink2,
      ToolCallStatus.prepared ||
      ToolCallStatus.awaitingConfirmation ||
      ToolCallStatus.executing => qy.accent,
    };
  }

  static QiaoyueIconData statusIcon(ToolCallStatus status) => switch (status) {
    ToolCallStatus.prepared => QiaoyueIcons.pending,
    ToolCallStatus.awaitingConfirmation => QiaoyueIcons.awaitConfirm,
    ToolCallStatus.executing => QiaoyueIcons.running,
    ToolCallStatus.succeeded => QiaoyueIcons.success,
    ToolCallStatus.failed => QiaoyueIcons.error,
    ToolCallStatus.rejected => QiaoyueIcons.rejected,
    ToolCallStatus.cancelled => QiaoyueIcons.cancelled,
  };

  /// 该状态是否仍在进行（用于显示进度动画）。
  static bool isInFlight(ToolCallStatus status) => switch (status) {
    ToolCallStatus.prepared ||
    ToolCallStatus.awaitingConfirmation ||
    ToolCallStatus.executing => true,
    _ => false,
  };

  /// 策略文案。
  static String policyLabel(ToolPolicy policy) => switch (policy) {
    ToolPolicy.allow => '直接执行',
    ToolPolicy.ask => '需要确认',
    ToolPolicy.deny => '禁止使用',
  };

  /// 执行通道文案：确认面板与执行记录都显示实际通道，不按工具名猜。
  static String channelLabel(ExecutionChannel channel) => switch (channel) {
    ExecutionChannel.app => '应用内',
    ExecutionChannel.accessibility => '无障碍服务',
    ExecutionChannel.shizuku => 'Shizuku',
    ExecutionChannel.root => 'Root',
    ExecutionChannel.unknown => '未知通道',
  };

  /// 用户决定文案；未要求确认时为 null。
  static String decisionLabel(ToolCallRecord record) =>
      switch (record.decision) {
        ToolDecision.approvedForRun =>
          record.toolName == 'browser' ? '允许本轮浏览器操作' : '允许本轮操作应用',
        ToolDecision.approved =>
          record.permission == null &&
                  record.source?.kind != ToolSourceKind.mcp &&
                  applicationOperationTools.contains(record.toolName)
              ? '已允许'
              : '允许一次',
        ToolDecision.rejected => '拒绝',
        ToolDecision.expired => '超时未决定',
        null =>
          record.permission?.grantScope == PermissionGrantScope.run
              ? '沿用本轮授权'
              : '未要求确认',
      };

  /// 确认面板展示的参数：标签 + 真实值。
  ///
  /// 未在下面登记的工具也逐条展示原始参数；长正文使用明确标注的预览。
  static List<ToolParameterDetail> parameterDetails(ToolCallRecord record) {
    final arguments = record.arguments;
    if (arguments.isEmpty) return const [];
    final labels =
        _parameterLabels[virtualDisplayTools.contains(record.toolName)
            ? 'shizuku_display'
            : record.toolName];
    final details = <ToolParameterDetail>[];
    final seen = <String>{};
    final browserView = record.toolName == 'browser'
        ? BrowserToolViewData.fromRecord(record)
        : null;
    Object? sanitizeArgValue(String key, Object? raw) {
      if (record.toolName == 'http_request') {
        if (key == 'url' && raw is String) {
          return sanitizeHttpUrlForDisplay(raw);
        }
        if (key == 'headers' && raw is Map) {
          return sanitizeHttpHeadersForDisplay(raw);
        }
      }
      if (record.toolName == 'web_fetch' && key == 'url' && raw is String) {
        return sanitizeHttpUrlForDisplay(raw);
      }
      if (record.toolName == 'delegate_task') {
        if (key == 'profile' && raw is String) {
          return subagentProfileLabel(raw);
        }
        if ((key == 'task' || key == 'context') && raw is String) {
          return sanitizeSubagentText(raw);
        }
        return raw;
      }
      if (record.toolName == 'read_ui_spec' &&
          key == 'topic' &&
          raw is String) {
        return uiSpecTopicLabel(raw);
      }
      if (browserView == null) return raw;
      if (key == 'url' && raw is String) {
        final safe = sanitizeBrowserUrlForDisplay(raw);
        return safe.isEmpty ? raw : safe;
      }
      if (key == 'text' &&
          browserView.action == 'type' &&
          browserView.isPassword) {
        return '•' * browserView.typedLength.clamp(4, 12);
      }
      if (key == 'action' && raw is String) {
        return browserView.actionLabel;
      }
      return raw;
    }

    if (labels != null) {
      for (final entry in labels.entries) {
        if (!arguments.containsKey(entry.key)) continue;
        seen.add(entry.key);
        details.add(
          _detail(
            entry.key,
            entry.value,
            sanitizeArgValue(entry.key, arguments[entry.key]),
          ),
        );
      }
    }
    for (final entry in arguments.entries) {
      if (!seen.add(entry.key)) continue;
      final label =
          record.source?.kind != ToolSourceKind.mcp &&
              entry.key == 'description'
          ? '操作目的'
          : entry.key;
      details.add(
        _detail(entry.key, label, sanitizeArgValue(entry.key, entry.value)),
      );
    }
    return details;
  }

  /// 关键参数的中文标签；未登记的参数用原始键名。
  static const _parameterLabels = <String, Map<String, String>>{
    'web_search': {
      'queries': '搜索查询',
      'max_results': '返回来源数',
      'maxResults': '返回来源数',
    },
    r'$web_search': {'query': '搜索查询', 'queries': '搜索查询'},
    'web_fetch': {'url': '网页地址'},
    'browser': {
      'action': '浏览器操作',
      'url': '网页地址',
      'direction': '方向',
      'tabId': '目标标签',
      'newTab': '新标签打开',
      'maxChars': '正文上限',
      'maxElements': '元素上限',
      'ref': '元素引用',
      'x': '视口 X 坐标',
      'y': '视口 Y 坐标',
      'text': '文本内容',
      'clear': '清空原内容',
      'submit': '提交表单',
      'value': '选项值',
      'label': '选项名称',
      'deltaY': '滚动像素',
      'ms': '等待毫秒',
      'selector': 'CSS 选择器',
      'level': '日志级别',
      'limit': '条数上限',
      'script': '执行脚本',
      'path': '工作区路径',
      'attachment': '会话附件',
      'all': '关闭全部',
      'timeoutMs': '超时（毫秒）',
    },
    'shizuku_display': {
      'action': '虚拟屏操作',
      'packageName': '目标应用',
      'screenshotId': '参照截图',
      'x': '图片 X 坐标',
      'y': '图片 Y 坐标',
      'endX': '终点 X 坐标',
      'endY': '终点 Y 坐标',
      'durationMs': '时长（毫秒）',
      'key': '按键',
      'text': '输入文字',
    },
    'read_memory': {'query': '检索关键字', 'category': '记忆分类', 'limit': '条数上限'},
    'read_history': {
      'sourceId': '历史来源',
      'cursor': '续读位置',
      'maxBytes': '返回上限（字节）',
    },
    'search_history': {
      'query': '检索关键字',
      'limit': '条数上限',
      'lookbackDays': '回溯天数',
    },
    'read_conversation': {
      'conversationId': '目标会话',
      'messageId': '定位消息',
      'window': '消息窗口',
      'direction': '读取方向',
      'cursor': '续读位置',
      'maxBytes': '返回上限（字节）',
    },
    'write_memory': {
      'content': '记忆内容',
      'scope': '所属范围',
      'category': '记忆分类',
      'pinned': '置顶',
      'expiresAt': '过期时间',
      'mode': '写入方式',
      'targetId': '目标条目',
      'expectedRevision': '预期版本',
      'force': '忽略相似提醒',
    },
    'update_memory': {
      'id': '记忆条目',
      'expectedRevision': '预期版本',
      'content': '更新内容',
      'category': '记忆分类',
      'enabled': '启用状态',
      'pinned': '置顶',
      'expiresAt': '过期时间',
      'clearExpiresAt': '清除过期时间',
      'mergeIds': '合并来源条目',
    },
    'delete_memory': {
      'id': '记忆条目',
      'expectedRevision': '预期版本',
      'suppress': '记录遗忘抑制',
      'suppressionTopic': '抑制主题',
    },
    'perform_gestures': {
      'packageName': '目标应用',
      'coordinateSpace': '坐标空间（默认屏幕像素）',
      'imageWidth': '参照图片宽度',
      'imageHeight': '参照图片高度',
      'actions': '手势组合（按声明的坐标空间顺序执行）',
    },
    'read_file': {'path': '读取路径', 'offset': '起始行', 'limit': '读取行数'},
    'video_metadata': {'video_id': '视频标识'},
    'video_read': {
      'video_id': '视频标识',
      'start_seconds': '起始时间',
      'end_seconds': '结束时间',
      'modalities': '读取内容',
      'frames': '采样参数',
    },
    'read_skill': {
      'name': 'Skill',
      'skillId': 'Skill',
      'relativePath': '文件',
      'offset': '读取位置',
    },
    'read_ui_spec': {'topic': '规范主题'},
    'manage_skill': {
      'action': '操作',
      'name': 'Skill',
      'skillDescription': '简介',
      'body': 'Skill 正文',
      'skillMd': '完整 SKILL.md',
      'files': '辅助文件',
      'path': '来源目录',
      'url': 'GitHub 链接',
      'replaceName': '替换目标',
      'enabled': '全局启用',
      'bindToAssistant': '绑定到当前助手',
    },
    'manage_mcp': {
      'action': '操作',
      'server': '服务',
      'name': '服务名称',
      'transport': '传输方式',
      'url': '服务地址',
      'command': '启动程序',
      'args': '启动参数',
      'cwd': '工作目录',
      'env': '环境变量',
      'requiresBearer': '需要 Bearer 令牌',
      'secretHeaderKeys': '安全请求头项',
      'secretEnvKeys': '安全环境变量项',
      'prompt': '填写说明',
      'json': 'MCP 配置',
      'enabled': '全局启用',
      'bindToAssistant': '绑定到当前助手',
      'autoTest': '保存后测试连接',
      'connectTimeoutSeconds': '连接超时（秒）',
      'callTimeoutSeconds': '调用超时（秒）',
    },
    'tool_search': {
      'query': '搜索词',
      'category': '检索范围',
      'tool': '工具名称',
      'server': '服务',
      'limit': '条数上限',
      'offset': '起始位置',
      'includeSchema': '包含参数定义',
      'propertyPath': '参数属性路径',
      'activate': '激活原生调用',
    },
    'mcp_search': {
      'query': '搜索词',
      'tool': '工具名称',
      'server': '服务',
      'limit': '条数上限',
      'offset': '起始位置',
      'includeSchema': '包含参数定义',
      'propertyPath': '参数属性路径',
    },
    'mcp_call': {'server': '服务', 'tool': '工具', 'arguments': '参数'},
    'delegate_task': {
      'profile': '子代理档案',
      'task': '任务目标',
      'context': '补充背景',
      'maxTurns': '轮次上限',
    },
    'write_file': {'path': '写入路径', 'directory': '授权目录', 'content': '写入内容'},
    'edit_file': {'path': '编辑路径', 'edits': '文本替换'},
    'list_files': {'path': '目录', 'offset': '起始条目', 'limit': '条目数'},
    'grep': {
      'pattern': '搜索模式',
      'path': '搜索路径',
      'glob': '文件过滤',
      'ignoreCase': '忽略大小写',
      'literal': '字面匹配',
      'context': '前后文行数',
      'limit': '匹配上限',
    },
    'find': {'pattern': '文件模式', 'path': '搜索目录', 'limit': '结果上限'},
    'shell': {
      'command': '命令',
      'cwd': '工作目录',
      'timeout': '执行超时（秒）',
      'background': '后台运行',
      'yieldMs': '等待时间（毫秒）',
      'title': '任务名称',
      'notifyOnCompletion': '完成后继续 AI 回复',
    },
    'task_list': {'activeOnly': '仅运行中', 'offset': '起始条目', 'limit': '条目数'},
    'task_output': {
      'taskId': '任务 ID',
      'stdoutOffset': 'stdout 位置',
      'stderrOffset': 'stderr 位置',
      'maxBytes': '日志字节上限',
      'waitMs': '等待时间（毫秒）',
    },
    'task_stop': {'taskId': '任务 ID'},
    'http_request': {
      'url': '地址',
      'method': '方法',
      'headers': '请求头',
      'body': '请求正文',
    },
    'mcp_resource': {'action': '操作', 'server': 'MCP 服务', 'uri': '资源 URI'},
    'mcp_prompt': {
      'action': '操作',
      'server': 'MCP 服务',
      'name': '提示词名称',
      'arguments': '模板参数',
    },
    'generate_image': {
      'prompt': '生图提示词',
      'description': '调用目的',
      'aspect_ratio': '画面比例',
      'aspectRatio': '画面比例',
      'size': '输出尺寸',
      'quality': '画质档位',
      'background': '背景类型',
      'output_format': '输出格式',
      'count': '生成张数',
      'negative_prompt': '排除元素',
      'reference_images': '参考图片',
      'mask_image': '重绘蒙版',
    },
    'generate_video': {
      'prompt': '视频提示词',
      'description': '调用目的',
      'first_frame': '首帧参考图',
      'last_frame': '尾帧参考图',
      'reference_images': '参考图片',
      'resume_task_id': '续查任务编号',
      'aspect_ratio': '画面比例',
      'aspectRatio': '画面比例',
      'ratio': '画面比例',
      'resolution': '分辨率',
      'size': '输出尺寸',
      'duration': '时长（秒）',
      'seconds': '时长（秒）',
      'generate_audio': '生成音频',
      'generateAudio': '生成音频',
      'audio': '生成音频',
      'negative_prompt': '排除元素',
      'prompt_extend': '提示词扩写',
      'watermark': '水印',
    },
    'wait_for_user': {'prompt': '提示说明'},
    'ask_question': {'questions': '问题列表'},
    'system_info': {},
    'install_packages': {},
    'list_apps': {
      'query': '筛选关键词',
      'sort': '排序方式',
      'offset': '起始条目',
      'limit': '返回数量',
    },
    'open_app': {'packageName': '目标应用'},
    'inspect_ui': {'packageName': '目标应用'},
    'click_node': {'nodeId': '控件编号', 'packageName': '目标应用'},
    'scroll': {'nodeId': '控件编号', 'direction': '滚动方向', 'packageName': '目标应用'},
    'input_text': {'nodeId': '控件编号', 'text': '输入文本', 'packageName': '目标应用'},
    'capture_screen': {'packageName': '目标应用'},
  };

  /// 正文类参数按多行展示；其余按单行值展示。
  static const _multilineKeys = {
    'content',
    'body',
    'skillMd',
    'json',
    'script',
    'task',
    'context',
  };

  static ToolParameterDetail _detail(String key, String label, Object? value) {
    if (value == null) {
      return ToolParameterDetail(name: key, label: label, value: '（未提供）');
    }
    if (value is String) {
      final multiline = _multilineKeys.contains(key);
      return ToolParameterDetail(
        name: key,
        label: label,
        value: multiline ? _preview(value) : value,
        multiline: multiline,
      );
    }
    // 结构化参数（请求头等）按缩进 JSON 展示，原样呈现真实取值。
    return ToolParameterDetail(
      name: key,
      label: label,
      value: const JsonEncoder.withIndent('  ').convert(value),
      multiline: true,
    );
  }

  /// 长正文的预览上限：确认面板要能看清开头，但不必渲染整份文件。
  static const _previewChars = 1200;

  static String _preview(String text) {
    if (text.length <= _previewChars) return text;
    return '${text.substring(0, _previewChars)}\n'
        '……（共 ${text.length} 字，以上为前 $_previewChars 字）';
  }

  static const storageFailureMessage = '相月未能保存这次对话，任务已停止。';

  /// 展示本次输出正文与必要结果信息；没有输出时才使用状态说明。
  static String outputText(ToolCallRecord record) {
    final result = record.result;
    if (result != null && result.isNotEmpty) {
      return presentToolOutput(record, result);
    }
    if (record.errorCode == 'storageError') return storageFailureMessage;
    if (record.hasUncertainOutcome) {
      return '操作已发出但结果不明，未自动撤销；继续前须先查证状态。';
    }
    return switch (record.status) {
      ToolCallStatus.prepared => '参数已就绪，等待执行',
      ToolCallStatus.awaitingConfirmation => '等待你确认这次动作',
      ToolCallStatus.executing => '正在执行',
      ToolCallStatus.succeeded => '（无输出）',
      ToolCallStatus.failed => '执行失败',
      ToolCallStatus.rejected => '未执行（已拒绝）',
      ToolCallStatus.cancelled => '已取消',
    };
  }
}

/// 确认面板里的一行参数：标签与真实值。
class ToolParameterDetail {
  const ToolParameterDetail({
    required this.name,
    required this.label,
    required this.value,
    this.multiline = false,
  });

  /// 工具参数里的原始键名，用于稳定的界面标识。
  final String name;

  final String label;

  /// 实际参数值（长正文为带总字数的预览）。
  final String value;

  /// 是否按多行文本展示（文件内容、请求正文与结构化参数）。
  final bool multiline;
}
