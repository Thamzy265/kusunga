// M1.11, tester, open finding T1: the recorder takes Cmd+W as the global
// picker shortcut. It then opens the picker from every app instead of closing
// their tabs and windows, and Cmd+W no longer closes the history window.
import 'package:flutter_test/flutter_test.dart';
import 'package:kusunga/picker/picker_controller.dart';
import 'package:kusunga/picker/shortcut.dart';

import '../support/fakes.dart';
import 'fake_picker_port.dart';

void main() {
  test(
    'Mac: Cmd+W, the Close command, is refused as the picker shortcut',
    () async {
      final c = PickerController(
        port: FakePickerPort(),
        log: FakeLog(),
        isMac: true,
      );
      addTearDown(c.dispose);

      final change = await c.changeShortcut(
        const PickerShortcut({ShortcutModifier.meta}, 'w'),
      );

      expect(change, isNot(ShortcutChange.saved));
    },
    skip: 'Open finding T1 (M1.11): Cmd+W is not reserved. Remove with a fix.',
  );
}
