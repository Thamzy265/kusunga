import 'package:flutter/widgets.dart';

/// Something on screen with changes that a quit would lose: the snippet
/// editor (M1.14, `docs/design/ask-before-quit.md`).
abstract interface class UnsavedWork {
  /// Read at the moment of the quit.
  bool get hasUnsavedChanges;

  /// Asks the user. True: the quit may go on, and nothing is unsaved any
  /// more. False: stay open.
  Future<bool> askBeforeQuit();
}

/// Where the open editor tells the quit flow that it is there. One editor is
/// open at a time, so there is one place.
class QuitGuard {
  UnsavedWork? _work;

  void register(UnsavedWork work) => _work = work;

  /// An editor that is still closing must not remove the next one.
  void unregister(UnsavedWork work) {
    if (identical(_work, work)) _work = null;
  }

  bool get hasUnsavedChanges => _work?.hasUnsavedChanges ?? false;

  /// See [UnsavedWork.askBeforeQuit]. True with nothing to ask about.
  Future<bool> ask() async => await _work?.askBeforeQuit() ?? true;
}

/// Gives the editor the app's [QuitGuard]. It sits above the navigator, so
/// dialogs find it too.
class QuitGuardScope extends InheritedWidget {
  const QuitGuardScope({super.key, required this.guard, required super.child});

  final QuitGuard guard;

  static QuitGuard? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<QuitGuardScope>()?.guard;

  @override
  bool updateShouldNotify(QuitGuardScope old) => guard != old.guard;
}
