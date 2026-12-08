import 'dart:async';

import 'package:phase/core/native/phase_core.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await PhaseCore.ensureInitialized();
  await testMain();
}
