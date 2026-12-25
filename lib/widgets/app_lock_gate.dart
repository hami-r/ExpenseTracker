import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_lock_controller.dart';
import '../screens/biometric_lock_screen.dart';

/// Covers the whole app, dialogs included, while it is locked. The screens
/// underneath stay alive so nothing being entered is lost.
class AppLockGate extends StatelessWidget {
  final Widget child;

  const AppLockGate({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final locked = context.select<AppLockController, bool>((c) => c.isLocked);
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: locked,
          child: ExcludeSemantics(excluding: locked, child: child),
        ),
        if (locked) const BiometricLockScreen(),
      ],
    );
  }
}
