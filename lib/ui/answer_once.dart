import 'package:material_ui/material_ui.dart';

/// Whether nothing is open over [context]'s page or dialog and it is not
/// closing. It changes at once when a route is pushed or popped, but a key or
/// a screen reader's press can still arrive from the frame before. True where
/// there is no route.
bool isOnTop(BuildContext context) => ModalRoute.isCurrentOf(context) ?? true;

/// A button or key that closes its own dialog, with [answer]. A second press
/// before the next frame does nothing: a plain `Navigator.pop` would close
/// what is under the dialog, even the main page (M1.15 P1).
void answerOnce<T extends Object?>(BuildContext context, [T? answer]) {
  if (isOnTop(context)) Navigator.of(context).pop(answer);
}

/// Closes [context]'s own dialog, with [result], once its work is done, and
/// nothing else: if something opened over it meanwhile, that stays.
void closeOwnDialog<T extends Object?>(BuildContext context, [T? result]) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  if (route.isCurrent) {
    Navigator.of(context).pop(result);
  } else {
    Navigator.of(context).removeRoute(route, result);
  }
}

/// A menu item that is picked once (see [answerOnce]): a stock one closes
/// what is under the menu on a second press.
class AnswerOnceMenuItem<T> extends PopupMenuItem<T> {
  const AnswerOnceMenuItem({
    super.key,
    super.value,
    super.enabled,
    super.child,
  });

  @override
  PopupMenuItemState<T, AnswerOnceMenuItem<T>> createState() =>
      _AnswerOnceMenuItemState<T>();
}

class _AnswerOnceMenuItemState<T>
    extends PopupMenuItemState<T, AnswerOnceMenuItem<T>> {
  @override
  void handleTap() {
    if (isOnTop(context)) super.handleTap();
  }
}
