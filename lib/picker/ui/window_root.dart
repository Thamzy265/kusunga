import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../history/history_service.dart';
import '../../history/ui/history_host.dart';
import '../../settings/login_item.dart';
import '../../settings/ui/your_data_section.dart';
import '../../shortcuts/shortcut_service.dart';
import '../../shortcuts/ui/ignored_apps_editor.dart';
import '../../shortcuts/ui/typed_shortcuts_section.dart';
import '../picker_controller.dart';
import 'picker_settings_section.dart';

/// The main page: the history screen with the picker's settings and typed
/// shortcuts. `PickerLayer` shows the picker and the toast above it.
class WindowRoot extends StatefulWidget {
  const WindowRoot({
    super.key,
    required this.history,
    required this.picker,
    this.dataProfile,
    this.dataProfileRejected = false,
    this.shortcuts,
    this.loginItem,
    this.yourData,
  });

  final Future<HistoryService> history;

  /// Settings › Your data (M1.8).
  final YourDataSetup? yourData;
  final PickerController picker;

  /// Launch at login for the Settings tab (M1.7).
  final LoginItemService? loginItem;

  /// Typed shortcuts (M1.5), once the history has opened. Without it the
  /// Snippets tab has no "Typed shortcuts" section.
  final Future<ShortcutService>? shortcuts;

  /// The test data profile in use, if any (see `HistoryHost.dataProfile`).
  final String? dataProfile;

  /// See `HistoryHost.dataProfileRejected`.
  final bool dataProfileRejected;

  @override
  State<WindowRoot> createState() => _WindowRootState();
}

class _WindowRootState extends State<WindowRoot> {
  /// The picker shortcut's Change button in Settings, which "Change in
  /// Settings" in the History banner focuses (M1.7 F9).
  final _changeShortcut = FocusNode(debugLabel: 'Change picker shortcut');

  @override
  void dispose() {
    _changeShortcut.dispose();
    super.dispose();
  }

  Widget? _shortcutsSection() {
    final shortcuts = widget.shortcuts;
    if (shortcuts == null) return null;
    return FutureBuilder<ShortcutService>(
      future: shortcuts,
      builder: (context, snap) => snap.data == null
          ? const SizedBox.shrink()
          : TypedShortcutsSection(
              service: snap.data!,
              isMac: defaultTargetPlatform == TargetPlatform.macOS,
              // This context is inside the main window (M1.6).
              onEditIgnoredApps: () => HistoryHost.showIgnoredApps(context),
            ),
    );
  }

  /// The ignored-apps list for the Privacy tab (M1.6): the same list typed
  /// shortcuts use, always editable there.
  Widget? _ignoredAppsEditor() {
    final shortcuts = widget.shortcuts;
    if (shortcuts == null) return null;
    return FutureBuilder<ShortcutService>(
      future: shortcuts,
      builder: (context, snap) => snap.data == null
          ? const SizedBox.shrink()
          : IgnoredAppsEditor(service: snap.data!),
    );
  }

  @override
  Widget build(BuildContext context) {
    final picker = widget.picker;
    // The page's own animations stop while the picker or the toast shows. Not
    // in `PickerLayer`, above the navigator: that would stop the dialogs too,
    // and one that opens or closes behind the picker must finish.
    return ListenableBuilder(
      listenable: picker,
      builder: (_, page) =>
          TickerMode(enabled: picker.mode == WindowMode.manage, child: page!),
      child: HistoryHost(
        history: widget.history,
        initial: picker.history,
        topSlot: PickerSettingsSection(
          controller: picker,
          parts: PickerSettingsParts.notices,
        ),
        pickerShortcutSlot: PickerSettingsSection(
          controller: picker,
          parts: PickerSettingsParts.shortcut,
          changeFocus: _changeShortcut,
        ),
        pickerShortcutFocus: _changeShortcut,
        loginItem: widget.loginItem,
        yourData: widget.yourData,
        snippetsTopSlot: _shortcutsSection(),
        ignoredAppsSlot: _ignoredAppsEditor(),
        dataProfile: widget.dataProfile,
        dataProfileRejected: widget.dataProfileRejected,
      ),
    );
  }
}
