import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// Leaves the current page: back to the previous one when there is one,
/// otherwise to Home (e.g. a page opened from a notification or a link).
void goBackOrHome(BuildContext context) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go('/home');
  }
}
