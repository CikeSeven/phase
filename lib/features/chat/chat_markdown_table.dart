import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import 'chat_markdown.dart';
import 'chat_markdown_scroll_view.dart';

class ChatMarkdownTable extends StatelessWidget {
  const ChatMarkdownTable({
    required this.rows,
    required this.config,
    super.key,
  });

  final List<CustomTableRow> rows;
  final GptMarkdownConfig config;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final qy = context.qy;
    final headerTextStyle = TextStyle(
      fontSize: 12,
      height: 18 / 12,
      fontWeight: FontWeight.w600,
      color: qy.ink2,
    );
    final bodyTextStyle = TextStyle(
      fontSize: 13,
      height: 20 / 13,
      fontWeight: FontWeight.w400,
      color: qy.ink,
    );

    return RepaintBoundary(
      child: MediaQuery.withNoTextScaling(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
          child: Material(
            color: qy.surface,
            shape: RoundedRectangleBorder(
              borderRadius: AppRadius.innerAll,
              side: BorderSide(color: qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: ChatMarkdownScrollView(
              child: Table(
                textDirection: config.textDirection,
                defaultColumnWidth: const IntrinsicColumnWidth(),
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                border: TableBorder(
                  horizontalInside: BorderSide(color: qy.dashed),
                ),
                children: [
                  for (final row in rows)
                    TableRow(
                      decoration: BoxDecoration(
                        color: row.isHeader ? qy.code : qy.surface,
                      ),
                      children: [
                        for (final field in row.fields)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            child: _buildCell(
                              context,
                              field,
                              row.isHeader ? headerTextStyle : bodyTextStyle,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCell(
    BuildContext context,
    CustomTableField field,
    TextStyle cellStyle,
  ) {
    final text = field.data.trim();
    if (!markdownTextHasInlineSyntax(text)) {
      return Text(
        text,
        textAlign: field.alignment,
        textDirection: config.textDirection,
        style: cellStyle,
      );
    }
    return MdWidget(
      context,
      text,
      false,
      config: config.copyWith(
        scope: MarkdownScope.tableCell,
        textAlign: field.alignment,
        style: cellStyle,
      ),
    );
  }
}
