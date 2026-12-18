import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/icons/icons.dart';

/// 本地品牌标识；彩色标识保留原色，单色标识适配深浅巧月画布。
class ProviderLogo extends StatelessWidget {
  const ProviderLogo({
    required this.presetId,
    super.key,
    this.size = 36,
    this.logoSize = 20,
  }) : assert(size > 0),
       assert(logoSize > 0);

  final String presetId;
  final double size;
  final double logoSize;

  static const _assets = {
    'openai': 'openai',
    'anthropic': 'anthropic',
    'google': 'google',
    'deepseek': 'deepseek',
    'moonshot': 'moonshot',
    'moonshot-intl': 'moonshot',
    'zhipu': 'zhipu',
    'zai': 'zai',
    'qwen': 'qwen',
    'siliconflow': 'siliconflow',
    'minimax': 'minimax',
    'minimax-cn': 'minimax',
    'opencode': 'opencode',
    'opencode-go': 'opencode',
    'openrouter': 'openrouter',
    'groq': 'groq',
    'xai': 'xai',
    'mistral': 'mistral',
    'cerebras': 'cerebras',
    'together': 'together',
    'fireworks': 'fireworks',
    'nvidia': 'nvidia',
    'huggingface': 'huggingface',
    'baseten': 'baseten',
    'vercel-ai-gateway': 'vercel-ai-gateway',
    'ollama': 'ollama',
  };

  static const _coloredAssets = {
    'google',
    'deepseek',
    'zhipu',
    'qwen',
    'siliconflow',
    'minimax',
    'mistral',
    'cerebras',
    'together',
    'fireworks',
    'nvidia',
    'huggingface',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final asset = _assets[presetId];
    if (asset == null) {
      return ExcludeSemantics(
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: qy.user,
            borderRadius: AppRadius.innerAll,
          ),
          child: QiaoyueIcon(
            QiaoyueIcons.cloud,
            size: logoSize * 0.85,
            color: qy.ink,
          ),
        ),
      );
    }
    final colored = _coloredAssets.contains(asset);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colored ? Colors.white : qy.user,
          borderRadius: AppRadius.innerAll,
          border: colored ? Border.all(color: qy.line) : null,
        ),
        child: SvgPicture.asset(
          'assets/provider_logos/$asset.svg',
          width: logoSize,
          height: logoSize,
          theme: SvgTheme(currentColor: colored ? Colors.black : qy.ink),
          colorFilter: colored
              ? null
              : ColorFilter.mode(qy.ink, BlendMode.srcIn),
        ),
      ),
    );
  }
}
