import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../picker_controller.dart';
import 'picker_panel.dart';
import 'picker_toast.dart';

/// Shows the picker and the toast above everything the main window has open:
/// the page, dialogs and menus (M1.15,
/// `docs/design/keyboard-and-dialog-faults.md`). [child] is the app's
/// navigator, which has them all.
///
/// While the picker or the toast shows, the navigator stays built (hidden, not
/// rebuilt) at the size it had, so a pending Undo, an unfinished edit, an open
/// dialog and the scroll positions are still there when the window comes
/// back. It is not drawn, not read by a screen reader and gets no pointer, key
/// or focus. Then the focus goes back to what had it.
class PickerLayer extends StatefulWidget {
  const PickerLayer({
    super.key,
    required this.picker,
    required this.navigator,
    required this.child,
  });

  final PickerController picker;

  /// The key of the navigator in [child].
  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  @override
  State<PickerLayer> createState() => _PickerLayerState();
}

class _PickerLayerState extends State<PickerLayer> {
  late WindowMode _mode = widget.picker.mode;

  /// Above everything in the main window that can have the focus. While it is
  /// shut, nothing in there can take or keep the focus.
  late final _gate = FocusNode(
    debugLabel: 'main window',
    canRequestFocus: false,
    skipTraversal: true,
    descendantsAreFocusable: _mode == WindowMode.manage,
  );

  /// What had the focus when the main window was hidden, until it is given
  /// back.
  _Place? _place;

  /// The main window as last shown. While it is hidden it keeps this size, so
  /// the small picker and toast windows never lay it out again: under 600 px
  /// the editor, for one, is another layout, and changing to it and back
  /// would lose the scroll position and the focus.
  MediaQueryData? _shownMedia;

  /// Each picker is a new one: it opens on History with an empty search, also
  /// if the last one closed in the same frame.
  var _opened = 0;

  @override
  void initState() {
    super.initState();
    widget.picker.addListener(_onChange);
  }

  @override
  void didUpdateWidget(PickerLayer old) {
    super.didUpdateWidget(old);
    if (old.picker == widget.picker) return;
    old.picker.removeListener(_onChange);
    widget.picker.addListener(_onChange);
    _onChange();
  }

  @override
  void dispose() {
    widget.picker.removeListener(_onChange);
    _gate.dispose();
    super.dispose();
  }

  void _onChange() {
    final mode = widget.picker.mode;
    if (mode == _mode) return;
    final was = _mode;
    setState(() {
      _mode = mode;
      if (mode == WindowMode.picker) _opened++;
    });
    if (was == WindowMode.manage) {
      // At once, not in the next frame: a key that is already on its way must
      // not reach what is being hidden.
      _place ??= _Place.now();
      _gate.descendantsAreFocusable = false;
      if (WidgetsBinding.instance.schedulerPhase !=
          SchedulerPhase.persistentCallbacks) {
        FocusManager.instance.applyFocusChangesIfNeeded();
      }
    } else if (mode == WindowMode.manage) {
      _gate.descendantsAreFocusable = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _giveFocusBack());
    }
  }

  void _giveFocusBack() {
    final place = _place;
    if (!mounted || _mode != WindowMode.manage || place == null) return;
    _place = null;
    Route<dynamic>? top;
    // This only looks at the top route: it pops nothing.
    widget.navigator.currentState?.popUntil((route) {
      top = route;
      return true;
    });
    final context = top is ModalRoute
        ? (top as ModalRoute).subtreeContext
        : null;
    final scope = context == null ? null : FocusScope.of(context);
    if (scope == null || place.isIn(scope)) return place.restore();
    // What had the focus has closed, or something has opened over it.
    final start = top!.isFirst ? null : _autofocusIn(scope);
    (scope.focusedChild ?? start ?? scope).requestFocus();
  }

  /// The control that a dialog or page wanted to start with: it could not take
  /// the focus while it was hidden.
  static FocusNode? _autofocusIn(FocusScopeNode scope) {
    for (final node in scope.descendants) {
      final context = node.context;
      if (context == null || !node.canRequestFocus) continue;
      final focus = context.widget;
      if (focus is Focus && focus.autofocus) return node;
      final field = context.findAncestorStateOfType<EditableTextState>();
      if (field != null && field.widget.autofocus) return node;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final shown = _mode == WindowMode.manage;
    final media = MediaQuery.of(context);
    if (shown) _shownMedia = media;
    final hidden = _shownMedia ?? media.copyWith(size: const Size(800, 632));
    final size = shown ? null : hidden.size;
    return Stack(
      fit: StackFit.expand,
      children: [
        // The same widgets in both cases, so nothing in there is rebuilt.
        Offstage(
          offstage: !shown,
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: size?.width,
            maxWidth: size?.width,
            minHeight: size?.height,
            maxHeight: size?.height,
            child: MediaQuery(
              data: shown ? media : hidden,
              child: Focus.withExternalFocusNode(
                focusNode: _gate,
                includeSemantics: false,
                child: widget.child,
              ),
            ),
          ),
        ),
        if (_mode == WindowMode.picker)
          // The text field needs an Overlay, which a page has from the
          // navigator.
          Overlay.wrap(
            key: ValueKey(_opened),
            child: FocusScope(child: PickerPanel(controller: widget.picker)),
          ),
        if (_mode == WindowMode.toast)
          PickerToastView(controller: widget.picker),
      ],
    );
  }
}

/// What had the focus, and for a text field its selection and the scroll
/// positions around it: a field that gets the focus selects all its text or
/// scrolls to its caret.
class _Place {
  _Place._(this._node, this._field, this._scrolls)
    : _value = _field?.widget.controller.value;

  factory _Place.now() {
    final node = FocusManager.instance.primaryFocus;
    final context = node?.context;
    final field = context?.findAncestorStateOfType<EditableTextState>();
    final scrolls = <(ScrollableState, double)>[];
    void add(ScrollableState scrollable) {
      final position = scrollable.position;
      if (position.hasPixels) scrolls.add((scrollable, position.pixels));
    }

    if (context != null && field != null) {
      // The field's own, inside it, and those it is in.
      ScrollableState? own;
      void find(Element e) {
        if (own != null) return;
        if (e is StatefulElement && e.state is ScrollableState) {
          own = e.state as ScrollableState;
        } else {
          e.visitChildren(find);
        }
      }

      (context as Element).visitChildren(find);
      if (own != null) add(own!);
      var around = context.findAncestorStateOfType<ScrollableState>();
      while (around != null) {
        add(around);
        around = around.context.findAncestorStateOfType<ScrollableState>();
      }
    }
    return _Place._(node, field, scrolls);
  }

  final FocusNode? _node;
  final EditableTextState? _field;
  final TextEditingValue? _value;
  final List<(ScrollableState, double)> _scrolls;

  /// It is still there, can have the focus, and is in [scope].
  bool isIn(FocusScopeNode scope) {
    final node = _node;
    return node != null &&
        node.context != null &&
        node.canRequestFocus &&
        (node == scope || node.ancestors.contains(scope));
  }

  void restore() {
    final node = _node;
    if (node == null || node.context == null) return;
    node.requestFocus();
    final field = _field;
    if (field == null || !field.mounted) return;
    // The field answers to the focus now, so that its answer can be undone.
    FocusManager.instance.applyFocusChangesIfNeeded();
    final controller = field.widget.controller;
    if (controller.text == _value!.text) {
      controller.selection = _value.selection;
    }
    // It scrolls to its caret after the next frame.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!field.mounted) return;
        for (final (scrollable, pixels) in _scrolls) {
          if (!scrollable.mounted) continue;
          final position = scrollable.position;
          // What it scrolls may have become shorter behind the picker.
          position.jumpTo(
            clampDouble(
              pixels,
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        }
      })
      ..scheduleFrame();
  }
}
