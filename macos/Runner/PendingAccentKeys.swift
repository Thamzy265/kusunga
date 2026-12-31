import Carbon.HIToolbox
import Cocoa

/// Cmd+Q, Cmd+W, Cmd+H and Cmd+M while an accent waits for its letter
/// (Option+E, for one). The keyboard layout answers such a key by finishing
/// the accent. Flutter then takes the key for used and does not pass it on to
/// the menu, so the first press did nothing (M1.15 F4). Here the accent is
/// finished in the same way, and then the menu item is done, once: Flutter
/// never sees the key.
struct PendingAccentKeys {
  /// The app and window items. The Edit menu's keys stay with Flutter.
  static let actions: Set<Selector> = [
    #selector(NSApplication.terminate(_:)), #selector(NSWindow.performClose(_:)),
    #selector(NSApplication.hide(_:)), #selector(NSWindow.performMiniaturize(_:)),
  ]

  var menu: () -> NSMenu? = { NSApp.mainMenu }
  var typesWithKeyboardLayout: () -> Bool = Self.keyboardLayoutIsSelected

  /// Finishes the accent and does the item. False if this key is not such a
  /// case: nothing has been done then, and the key goes on as always.
  func perform(_ event: NSEvent, in responder: NSResponder?) -> Bool {
    guard event.type == .keyDown, event.modifierFlags.contains(.command),
      let client = responder as? NSTextInputClient, client.hasMarkedText(),
      // An input method, such as Japanese, may use the key itself.
      typesWithKeyboardLayout(),
      let context = (responder as? NSView)?.inputContext,
      let main = menu(), let (owner, index) = Self.item(for: event, in: main)
    else { return false }
    // What Flutter does with the key; the layout answers with the accent.
    _ = context.handleEvent(event)
    if client.hasMarkedText() {
      client.unmarkText()
      context.discardMarkedText()
    }
    owner.performActionForItem(at: index)
    return true
  }

  /// The enabled item of [actions] that has the key of [event], and its menu.
  static func item(for event: NSEvent, in menu: NSMenu) -> (NSMenu, Int)? {
    let mask: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
    // The letter that menus go by: the one the key has with Cmd, without Caps
    // Lock. Not `characters`: that has the accent in it too ("´q"). And not the
    // plain letter: with Dvorak - QWERTY ⌘, Russian or Greek, for example, the
    // key that is Q with Cmd types "'", "й" or ";" without it.
    guard let key = event.characters(byApplyingModifiers: .command), !key.isEmpty
    else { return nil }
    menu.update()
    for (index, item) in menu.items.enumerated() {
      if let submenu = item.submenu {
        if let found = self.item(for: event, in: submenu) { return found }
      } else if let action = item.action, actions.contains(action), item.isEnabled,
        item.keyEquivalent == key,
        item.keyEquivalentModifierMask.intersection(mask)
          == event.modifierFlags.intersection(mask)
      {
        return (menu, index)
      }
    }
    return nil
  }

  static func keyboardLayoutIsSelected() -> Bool {
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
      let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
    else { return false }
    return CFEqual(
      Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue(), kTISTypeKeyboardLayout)
  }
}
