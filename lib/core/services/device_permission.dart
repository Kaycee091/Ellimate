import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/theme/app_colors.dart';
import '../constants/app_constants.dart';
import '../security/app_lock_controller.dart';

/// Asks for a device permission only when a feature first needs it, after
/// saying why. Declining is always allowed. Returns true when granted.
///
/// [purpose] completes "while you …", e.g. "record voice notes".
/// [withoutIt] says what still works if the person declines.
Future<bool> ensureDevicePermission(
  BuildContext context, {
  required Permission permission,
  required String name,
  required IconData icon,
  required String purpose,
  required String withoutIt,
}) async {
  if (kIsWeb) return true; // the browser asks by itself
  var status = await permission.status;
  if (status.isGranted || status.isLimited) return true;
  if (!context.mounted) return false;

  if (status.isPermanentlyDenied || status.isRestricted) {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${_cap(name)} is off'),
        content: Text(
          'To $purpose, allow the $name for ${AppConstants.launcherName} '
          'in the phone settings. $withoutIt',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Not now')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Open settings')),
        ],
      ),
    );
    if (open == true) await AppLockController.whileSuspended(openAppSettings);
    return false;
  }

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(icon, color: AppColors.primaryCoral),
      title: Text('Use the $name?'),
      content: Text(
        '${AppConstants.appName} uses the $name only while you $purpose. '
        'Nothing is recorded or sent without you.',
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Continue')),
      ],
    ),
  );
  if (ok != true) return false;
  status = await AppLockController.whileSuspended(permission.request);
  return status.isGranted || status.isLimited;
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
