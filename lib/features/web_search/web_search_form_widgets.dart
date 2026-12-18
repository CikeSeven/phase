import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/web_search_settings.dart';
import '../../core/widgets/icons/icons.dart';

/// 针对数值参数优化的表单输入控件（巧月上方标签与等宽数字输入）。
class WebNumberField extends StatelessWidget {
  const WebNumberField({
    required this.controller,
    required this.label,
    required this.minimum,
    required this.maximum,
    required this.enabled,
    required this.onChanged,
    this.helperText,
    this.suffixText,
    this.prefixIcon,
    super.key,
  });

  final TextEditingController controller;
  final String label;
  final int minimum;
  final int maximum;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final String? helperText;
  final String? suffixText;
  final QiaoyueIconData? prefixIcon;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QiaoyueFieldLabel(label),
          TextFormField(
            controller: controller,
            enabled: enabled,
            keyboardType: TextInputType.number,
            style: QiaoyueTypography.mono(
              fontSize: 14,
              height: 22,
              color: qy.ink,
            ),
            decoration: InputDecoration(
              suffixText: suffixText,
              suffixStyle: TextStyle(fontSize: 13, color: qy.ink2),
            ),
            onChanged: onChanged,
            validator: (value) {
              final number = int.tryParse(value?.trim() ?? '');
              return number == null || number < minimum || number > maximum
                  ? '填写 $minimum 至 $maximum 的整数'
                  : null;
            },
          ),
          const SizedBox(height: 6),
          Text(
            helperText ?? '有效范围：$minimum–$maximum',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ],
      ),
    );
  }
}

/// 网页搜索提供方的统一徽标（巧月 36×36 圆角 10 图标框）。
class WebSearchProviderBadge extends StatelessWidget {
  const WebSearchProviderBadge({
    required this.kind,
    super.key,
    this.size = 36,
    this.iconSize = 18,
  });

  final WebSearchProviderKind kind;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (kind == WebSearchProviderKind.deepseek ||
        kind == WebSearchProviderKind.deepseekApi ||
        kind == WebSearchProviderKind.codexSearch) {
      final asset = kind == WebSearchProviderKind.codexSearch
          ? 'assets/provider_logos/openai.svg'
          : 'assets/provider_logos/deepseek.svg';
      return ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          child: SvgPicture.asset(asset, width: iconSize, height: iconSize),
        ),
      );
    }
    final icon = switch (kind) {
      WebSearchProviderKind.duckDuckGo => QiaoyueIcons.webSearch,
      WebSearchProviderKind.bing => QiaoyueIcons.webSearch,
      WebSearchProviderKind.exa => QiaoyueIcons.webSearch,
      WebSearchProviderKind.brave => QiaoyueIcons.toolRules,
      WebSearchProviderKind.tavily => QiaoyueIcons.webSearch,
      WebSearchProviderKind.perplexity => QiaoyueIcons.assistant,
      WebSearchProviderKind.searxng => QiaoyueIcons.server,
      WebSearchProviderKind.bocha => QiaoyueIcons.webSearch,
      WebSearchProviderKind.serper => QiaoyueIcons.webSearch,
      WebSearchProviderKind.jina => QiaoyueIcons.webSearch,
      WebSearchProviderKind.deepseek ||
      WebSearchProviderKind.deepseekApi ||
      WebSearchProviderKind.codexSearch => QiaoyueIcons.webSearch,
    };
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: qy.user,
          borderRadius: AppRadius.innerAll,
        ),
        child: QiaoyueIcon(icon, size: iconSize, color: qy.ink),
      ),
    );
  }
}

String webSearchProviderDescription(WebSearchProviderKind kind) =>
    switch (kind) {
      WebSearchProviderKind.duckDuckGo => '免 API Key，内置支持，开箱即用',
      WebSearchProviderKind.bing => '免 API Key，内置支持，基于 Bing 网页搜索',
      WebSearchProviderKind.deepseek => '基于 DeepSeek Messages 协议的原生网络搜索',
      WebSearchProviderKind.deepseekApi =>
        'DeepSeek 直连搜索接口（/v1/tools/search），零额外模型消耗',
      WebSearchProviderKind.codexSearch =>
        'Codex / OpenAI 独立搜索端点（/alpha/search）',
      WebSearchProviderKind.exa => '专为 AI 优化的神经语义与关键词检索',
      WebSearchProviderKind.brave => '基于独立网页索引的高性能隐私搜索',
      WebSearchProviderKind.tavily => '专为 AI Agent 设计的实时网络搜索',
      WebSearchProviderKind.perplexity => '基于 Sonar 模型的联网大模型问答',
      WebSearchProviderKind.searxng => '开源私有化部署的多引擎聚合搜索',
      WebSearchProviderKind.bocha => '面向 AI Agent 打造的高性能多源搜索',
      WebSearchProviderKind.serper => '基于 Google 索引的高速实时网页检索',
      WebSearchProviderKind.jina => '面向大语言模型优化的实时网页检索',
    };

AppTone webSearchProviderTone(WebSearchProviderKind kind) => switch (kind) {
  WebSearchProviderKind.duckDuckGo => AppTone.teal,
  WebSearchProviderKind.bing => AppTone.teal,
  WebSearchProviderKind.deepseek => AppTone.teal,
  WebSearchProviderKind.deepseekApi => AppTone.teal,
  WebSearchProviderKind.codexSearch => AppTone.primary,
  WebSearchProviderKind.exa => AppTone.lavender,
  WebSearchProviderKind.brave => AppTone.gold,
  WebSearchProviderKind.tavily => AppTone.teal,
  WebSearchProviderKind.perplexity => AppTone.lavender,
  WebSearchProviderKind.searxng => AppTone.primary,
  WebSearchProviderKind.bocha => AppTone.gold,
  WebSearchProviderKind.serper => AppTone.primary,
  WebSearchProviderKind.jina => AppTone.lavender,
};

/// 草稿离开时才询问；未完成的写入不能被返回动作误当作已保存。
class WebDraftBackGuard extends StatefulWidget {
  const WebDraftBackGuard({
    required this.dirty,
    required this.busy,
    required this.child,
    this.onBusyBack,
    super.key,
  });
  final bool dirty;
  final bool busy;
  final VoidCallback? onBusyBack;
  final Widget child;
  @override
  State<WebDraftBackGuard> createState() => _WebDraftBackGuardState();
}

class _WebDraftBackGuardState extends State<WebDraftBackGuard> {
  bool _leaving = false;
  bool _asking = false;
  Future<void> _back() async {
    if (_asking || _leaving) return;
    if (ModalRoute.of(context)?.willHandlePopInternally == true) {
      Navigator.of(context).pop();
      return;
    }
    if (widget.busy) {
      widget.onBusyBack?.call();
      return;
    }
    _asking = true;
    try {
      final discard = await showAppDialog<bool>(
        context: context,
        builder: (context) => AppDialog(
          title: '放弃未保存的更改？',
          description: '离开后当前草稿不会保存。',
          icon: QiaoyueIcons.discard,
          tone: AppTone.error,
          content: const SizedBox.shrink(),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              style: AppControlStyle.dangerPrimary(context, compact: true),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('放弃'),
            ),
          ],
        ),
      );
      if (!mounted || discard != true) return;
      setState(() => _leaving = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.pop();
      });
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _leaving || (!widget.dirty && !widget.busy),
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: widget.child,
  );
}
