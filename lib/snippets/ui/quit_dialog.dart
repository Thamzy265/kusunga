import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// The user's answer to a quit with an unsaved snippet edit.
enum QuitChoice { saveAndQuit, quitWithoutSaving, keepEditing }

/// The question before a quit loses an unsaved snippet edit (M1.14; copy and
/// focus in `docs/ui/saved-snippets.md`, "Quit dialog"). It never quotes the
/// snippet. Esc keeps editing; a click beside it does nothing.
Future<QuitChoice> showQuitDialog(BuildContext context) async =>
    await showDialog<QuitChoice>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _QuitDialog(),
    ) ??
    QuitChoice.keepEditing;

class _QuitDialog extends StatelessWidget {
  const _QuitDialog();

  @override
  Widget build(BuildContext context) {
    // Answered once: a second press before the next frame would close what is
    // under the question (R1).
    void close(QuitChoice choice) {
      if (ModalRoute.of(context)!.isCurrent) Navigator.of(context).pop(choice);
    }

    Widget button(
      String id,
      String label,
      QuitChoice choice, {
      bool autofocus = false,
    }) => Semantics(
      identifier: 'quit-dialog-$id',
      child: TextButton(
        autofocus: autofocus,
        onPressed: () => close(choice),
        child: Text(label),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            close(QuitChoice.keepEditing),
      },
      child: AlertDialog(
        // The buttons stay in view in a small window with large text.
        scrollable: true,
        title: const Text('Save changes before you quit?'),
        content: const Text("This snippet has changes that aren't saved."),
        actions: [
          button('save', 'Save and quit', QuitChoice.saveAndQuit),
          button(
            'discard',
            'Quit without saving',
            QuitChoice.quitWithoutSaving,
          ),
          button(
            'keep',
            'Keep editing',
            QuitChoice.keepEditing,
            autofocus: true,
          ),
        ],
      ),
    );
  }
}
