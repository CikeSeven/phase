/// 消息生成期间发送按钮支持的两种投递动作。
enum GeneratingSendAction {
  /// 加入待发队列，待当前回复完成后逐条发送。
  queue,

  /// 立即引导：流式期软打断当前回复，工具执行期跳过后续工具并注入。
  steer,
}

extension GeneratingSendActionX on GeneratingSendAction {
  String get label => switch (this) {
    GeneratingSendAction.queue => '排队',
    GeneratingSendAction.steer => '引导',
  };
}

/// 消息生成期间「单击 / 长按」发送按钮的组合配置。
enum GeneratingSendMode {
  /// 默认：单击排队，长按引导。
  tapQueueLongPressSteer,

  /// 单击引导，长按排队。
  tapSteerLongPressQueue,
}

extension GeneratingSendModeX on GeneratingSendMode {
  GeneratingSendAction get tapAction => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => GeneratingSendAction.queue,
    GeneratingSendMode.tapSteerLongPressQueue => GeneratingSendAction.steer,
  };

  GeneratingSendAction get longPressAction => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => GeneratingSendAction.steer,
    GeneratingSendMode.tapSteerLongPressQueue => GeneratingSendAction.queue,
  };

  String get label => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => '单击排队，长按引导',
    GeneratingSendMode.tapSteerLongPressQueue => '单击引导，长按排队',
  };

  String get shortLabel => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => '单击排队 · 长按引导',
    GeneratingSendMode.tapSteerLongPressQueue => '单击引导 · 长按排队',
  };

  String get description => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer =>
      '单击加入待发队列，当前回复完成后逐条发送；长按立即引导发送',
    GeneratingSendMode.tapSteerLongPressQueue =>
      '单击立即引导发送；长按加入待发队列，当前回复完成后逐条发送',
  };

  String get generatingHintText => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => '输入消息（点按排队 · 长按引导）…',
    GeneratingSendMode.tapSteerLongPressQueue => '输入消息（点按引导 · 长按排队）…',
  };

  String get awaitingBackgroundTasksHintText => switch (this) {
    GeneratingSendMode.tapQueueLongPressSteer => '等待后台任务（点按排队 · 长按立即发送）…',
    GeneratingSendMode.tapSteerLongPressQueue => '等待后台任务（点按立即发送 · 长按排队）…',
  };
}

GeneratingSendMode generatingSendModeFromName(String? name) {
  for (final mode in GeneratingSendMode.values) {
    if (mode.name == name) return mode;
  }
  return GeneratingSendMode.tapQueueLongPressSteer;
}
