/// 会话级对话模式，与 [PermissionMode]（权限与审批边界）完全正交。
///
/// - [ConversationMode.chat] 优先自然交流、问答、教学和创作；
/// - [ConversationMode.agent] 延续多步规划、持续推进、验证与交付。
/// 切换模式仅影响下一次运行快照，绝不自动提权或更改工具审批规则。
enum ConversationMode { chat, agent }

ConversationMode conversationModeFromName(
  String? name, {
  ConversationMode fallback = ConversationMode.agent,
}) => switch (name) {
  'chat' => ConversationMode.chat,
  'agent' => ConversationMode.agent,
  _ => fallback,
};

extension ConversationModePresentation on ConversationMode {
  String get label => switch (this) {
    ConversationMode.chat => 'Chat',
    ConversationMode.agent => 'Agent',
  };

  String get description => switch (this) {
    ConversationMode.chat => '优先自然交流、问答与创作，按需直调已授权工具',
    ConversationMode.agent => '面对复杂任务主动规划、持续推进、验证并汇报',
  };
}
