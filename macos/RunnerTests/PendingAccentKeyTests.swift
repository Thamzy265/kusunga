import Carbon.HIToolbox
import Cocoa
import FlutterMacOS
import XCTest

@testable import Kusunga

/// M1.15 F4: with an accent pending, the first Cmd+Q, Cmd+W, Cmd+H or Cmd+M
/// works, once, and the accent is kept. No window here is ever shown.
class PendingAccentKeyTests: XCTestCase {
  /// Stands in for Flutter's text input: it has the keyboard, and, like
  /// Flutter, it takes every key equivalent for itself.
  private class TextView: NSView, NSTextInputClient {
    var text = ""
    var marked = ""
    var keysTaken = 0
    lazy var context = Context(client: self)
    /// macOS's own text input, for the test with real key events.
    var realContext: NSTextInputContext?

    override var acceptsFirstResponder: Bool { true }
    override var inputContext: NSTextInputContext? { realContext ?? context }
    override func keyDown(with event: NSEvent) { _ = realContext?.handleEvent(event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      keysTaken += 1
      _ = realContext?.handleEvent(event)
      return true
    }

    private func plain(_ string: Any) -> String {
      (string as? NSAttributedString)?.string ?? string as! String
    }
    func insertText(_ string: Any, replacementRange: NSRange) {
      text += plain(string)
      marked = ""
    }
    func unmarkText() {
      text += marked
      marked = ""
    }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
      marked = plain(string)
    }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { NSRange(location: 0, length: marked.count) }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
      -> NSAttributedString?
    { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
      .zero
    }
    func characterIndex(for point: NSPoint) -> Int { 0 }
  }

  /// Stands in for macOS's text input: a key finishes the accent.
  private class Context: NSTextInputContext {
    var finishes = true
    var handled = 0
    var discarded = 0
    override func handleEvent(_ event: NSEvent) -> Bool {
      handled += 1
      let view = client as! TextView
      if finishes, view.hasMarkedText() {
        view.insertText(view.marked, replacementRange: NSRange(location: NSNotFound, length: 0))
      }
      return true
    }
    override func discardMarkedText() { discarded += 1 }
  }

  /// Counts what the menu does; the items' own actions never run in a test.
  private class Target: NSObject, NSMenuItemValidation {
    var done: [String] = []
    var textWhenDone: [String] = []
    var disabled: Set<Selector> = []
    weak var view: TextView?
    private func add(_ name: String) {
      done.append(name)
      textWhenDone.append(view?.text ?? "")
    }
    @objc func terminate(_ sender: Any?) { add("quit") }
    @objc func performClose(_ sender: Any?) { add("close") }
    @objc func hide(_ sender: Any?) { add("hide") }
    @objc func performMiniaturize(_ sender: Any?) { add("minimise") }
    @objc func hideOtherApplications(_ sender: Any?) { add("hide others") }
    @objc func copy(_ sender: Any?) { add("copy") }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { !disabled.contains(item.action!) }
  }

  private var view: TextView!
  private var target: Target!
  private var menu: NSMenu!
  private var layout = true
  private var keys: PendingAccentKeys!

  override func setUp() {
    _ = NSApplication.shared  // Menus send their actions through it.
    view = TextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
    view.text = "caf"
    view.marked = "´"
    target = Target()
    target.view = view
    layout = true
    menu = NSMenu()
    // As MainMenu.xib has them.
    for items: [(Selector, String, NSEvent.ModifierFlags)] in [
      [
        (#selector(NSApplication.hide(_:)), "h", .command),
        (#selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
        (#selector(NSApplication.terminate(_:)), "q", .command),
      ],
      [(#selector(NSText.copy(_:)), "c", .command)],
      [
        (#selector(NSWindow.performClose(_:)), "w", .command),
        (#selector(NSWindow.performMiniaturize(_:)), "m", .command),
      ],
    ] {
      let submenu = NSMenu()
      for (action, key, mask) in items {
        let item = submenu.addItem(withTitle: key, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        item.target = target
      }
      menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = submenu
    }
    keys = PendingAccentKeys(
      menu: { [unowned self] in self.menu },
      typesWithKeyboardLayout: { [unowned self] in self.layout })
  }

  /// The key that has [letter] on the keyboard layout in use.
  private func keyCode(_ letter: String) -> UInt16 {
    (0..<50).first {
      event(keyCode: $0, .command).characters(byApplyingModifiers: .command) == letter
    }!
  }

  private func event(
    _ type: NSEvent.EventType = .keyDown, keyCode: UInt16, _ flags: NSEvent.ModifierFlags,
    characters: String = ""
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: keyCode)!
  }

  /// As macOS makes it: the characters of a key also have the accent that waits.
  private func key(_ letter: String, _ flags: NSEvent.ModifierFlags = .command) -> NSEvent {
    event(keyCode: keyCode(letter.lowercased()), flags, characters: view.marked + letter)
  }

  /// Nothing was done, and the key goes on as always.
  private func assertLeftAlone(
    _ event: NSEvent, _ why: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let marked = view.marked
    XCTAssertFalse(keys.perform(event, in: view), why, file: file, line: line)
    XCTAssertEqual(target.done, [], why, file: file, line: line)
    XCTAssertEqual(view.marked, marked, why, file: file, line: line)
    XCTAssertEqual(view.text, "caf", why, file: file, line: line)
    XCTAssertEqual(view.context.handled, 0, why, file: file, line: line)
  }

  func testEachKeyWorksTheFirstTimeOnceAndKeepsTheAccent() {
    for (letter, name) in [("q", "quit"), ("w", "close"), ("h", "hide"), ("m", "minimise")] {
      setUp()
      XCTAssertTrue(keys.perform(key(letter), in: view), name)
      XCTAssertEqual(target.done, [name])
      XCTAssertEqual(target.textWhenDone, ["caf´"], "the accent is in the text by then")
      XCTAssertFalse(view.hasMarkedText())
      XCTAssertEqual(view.context.handled, 1)
    }
  }

  func testCapsLockChangesNothing() {
    XCTAssertTrue(keys.perform(key("Q", [.command, .capsLock]), in: view))
    XCTAssertEqual(target.done, ["quit"])
  }

  /// Some layouts join the two: "ẃ" (ABC - Extended).
  func testAnAccentThatJoinsTheLetterChangesNothing() {
    XCTAssertTrue(keys.perform(event(keyCode: keyCode("w"), .command, characters: "ẃ"), in: view))
    XCTAssertEqual(target.done, ["close"])
  }

  /// The Q of Dvorak - QWERTY ⌘: "q" with Cmd, "'" without. A made-up event,
  /// because a test can't change the keyboard layout.
  private class DvorakQwertyQ: NSEvent {
    override var type: NSEvent.EventType { .keyDown }
    override var modifierFlags: NSEvent.ModifierFlags { .command }
    override var characters: String? { "´q" }
    override var charactersIgnoringModifiers: String? { "'" }
    override func characters(byApplyingModifiers flags: NSEvent.ModifierFlags) -> String? {
      flags == .command ? "q" : "'"
    }
  }

  func testTheLetterIsTheOneTheKeyHasWithCmd() {
    XCTAssertTrue(keys.perform(DvorakQwertyQ(), in: view))
    XCTAssertEqual(target.done, ["quit"])
  }

  func testASecondPressIsAnOrdinaryKey() {
    XCTAssertTrue(keys.perform(key("w"), in: view))
    XCTAssertFalse(keys.perform(key("w"), in: view), "no accent any more: Flutter gets the key")
    XCTAssertEqual(target.done, ["close"])
  }

  func testAnAccentThatTheLayoutDoesNotFinishIsStillKept() {
    view.context.finishes = false
    XCTAssertTrue(keys.perform(key("q"), in: view))
    XCTAssertEqual(target.textWhenDone, ["caf´"])
    XCTAssertEqual(view.context.discarded, 1)
  }

  func testWithoutAnAccentTheKeyGoesOn() {
    view.marked = ""
    assertLeftAlone(key("q"), "no accent")
  }

  func testAnInputMethodKeepsTheKey() {
    layout = false
    view.marked = "にほん"
    assertLeftAlone(key("q"), "an input method")
  }

  func testOtherKeysGoOn() {
    assertLeftAlone(key("c"), "the Edit menu")
    assertLeftAlone(key("k"), "no item")
    assertLeftAlone(key("h", [.command, .option]), "Hide Others")
    assertLeftAlone(key("q", [.command, .shift]), "Shift+Cmd+Q")
    assertLeftAlone(key("q", [.command, .control]), "Ctrl+Cmd+Q")
    assertLeftAlone(key("q", []), "q")
    assertLeftAlone(event(keyCode: 127, .command), "a key without a letter")
  }

  func testADisabledOrMissingItemIsAsBefore() {
    target.disabled = [#selector(NSWindow.performClose(_:))]
    assertLeftAlone(key("w"), "disabled")
    menu = nil
    assertLeftAlone(key("q"), "no menu")
  }

  /// Close is off for a borderless window, which is what keeps Cmd+W off the
  /// picker and the toast (M1.11). AppKit itself decides here, not a stand-in.
  func testCloseStaysOffInTheBorderlessPickerAndToast() {
    let window = MainFlutterWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
      styleMask: [.titled, .closable], backing: .buffered, defer: true)
    menu.items.last!.submenu!.items[0].target = window
    XCTAssertNotNil(PendingAccentKeys.item(for: key("w"), in: menu), "the main window")
    window.styleMask = [.borderless]
    XCTAssertNil(PendingAccentKeys.item(for: key("w"), in: menu), "the picker")
    assertLeftAlone(key("w"), "the picker")
  }

  func testAResponderWithoutTextIsLeftAlone() {
    XCTAssertFalse(keys.perform(key("q"), in: nil))
    XCTAssertFalse(keys.perform(key("q"), in: NSView()))
    XCTAssertEqual(target.done, [])
  }

  func testAKeyReleaseIsLeftAlone() {
    assertLeftAlone(
      event(.keyUp, keyCode: keyCode("q"), .command, characters: "q"), "a key release")
  }

  /// Real events also say which Cmd key it was, and keypads and function keys
  /// add bits of their own: none of them is another shortcut.
  func testTheHardwareBitsChangeNothing() {
    let leftCommand = NSEvent.ModifierFlags(rawValue: 0x8)
    XCTAssertTrue(keys.perform(key("q", [.command, leftCommand, .function]), in: view))
    XCTAssertEqual(target.done, ["quit"])
  }

  /// The app's own menu has each handled item on the Cmd key the fix is for.
  func testTheAppMenuHasTheFourItemsOnTheirKeys() throws {
    let xib = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Runner/Base.lproj/MainMenu.xib")
    let document = try XMLDocument(contentsOf: xib)
    var found: [String: String] = [:]
    for case let item as XMLElement in try document.nodes(forXPath: "//menuItem[connections/action]") {
      let action = try XCTUnwrap(item.nodes(forXPath: "./connections/action").first as? XMLElement)
      let selector = try XCTUnwrap(action.attribute(forName: "selector")?.stringValue)
      guard PendingAccentKeys.actions.contains(NSSelectorFromString(selector)) else { continue }
      XCTAssertEqual(
        try item.nodes(forXPath: "./modifierMask").count, 0, "\(selector): Cmd alone")
      found[selector] = item.attribute(forName: "keyEquivalent")?.stringValue
    }
    XCTAssertEqual(
      found,
      ["terminate:": "q", "performClose:": "w", "hide:": "h", "performMiniaturize:": "m"])
  }

  /// The whole path in the window, which AppKit asks first.
  func testTheWindowDoesTheItemInsteadOfFlutter() {
    let window = MainFlutterWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.pendingAccentKeys = keys
    window.contentView!.addSubview(view)
    XCTAssertTrue(window.makeFirstResponder(view))

    XCTAssertTrue(window.performKeyEquivalent(with: key("q")))
    XCTAssertEqual(target.done, ["quit"])
    XCTAssertEqual(view.text, "caf´")
    XCTAssertEqual(view.keysTaken, 0, "Flutter must not get the key as well")

    XCTAssertTrue(window.performKeyEquivalent(with: key("q")))
    XCTAssertEqual(target.done, ["quit"])
    XCTAssertEqual(view.keysTaken, 1, "an ordinary key is Flutter's")
  }

  /// Every key of the keyboard with every set of modifiers: with an accent
  /// pending, the item done is the one the menu itself does for that key.
  /// Fn (`.maskSecondaryFn`) is not in the sets: the menu does nothing for
  /// Fn+Cmd+Q, and this code, which leaves Fn out of its mask, quits.
  func testEveryKeyIsDoneAsTheMenuDoesIt() throws {
    let handled = ["quit", "close", "hide", "minimise"]
    let flagSets: [CGEventFlags] = [
      .maskCommand, [.maskCommand, .maskShift], [.maskCommand, .maskAlternate],
      [.maskCommand, .maskControl], [.maskCommand, .maskAlphaShift],
      [.maskCommand, .maskShift, .maskAlphaShift],
      [.maskCommand, .maskNumericPad],
    ]
    var found: Set<String> = []
    for flags in flagSets {
      for code in UInt16(0)..<128 {
        let cg = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
        cg.flags = flags
        guard let real = NSEvent(cgEvent: cg), real.type == .keyDown else { continue }
        target.done = []
        // AppKit throws for a key with no characters at all.
        if real.characters?.isEmpty == false { _ = menu.performKeyEquivalent(with: real) }
        let byTheMenu = target.done.filter(handled.contains)

        target.done = []
        let pending = event(
          keyCode: code, real.modifierFlags, characters: "´" + (real.characters ?? ""))
        if let (owner, index) = PendingAccentKeys.item(for: pending, in: menu) {
          owner.performActionForItem(at: index)
        }
        XCTAssertEqual(target.done, byTheMenu, "key \(code), flags \(flags.rawValue)")
        found.formUnion(target.done)
      }
    }
    XCTAssertEqual(found, Set(handled), "the comparison is not of nothing with nothing")
  }

  func testTheEditKeysStayWithFlutter() {
    let edit: [(String, String)] = [
      ("x", "cut:"), ("v", "paste:"), ("z", "undo:"), ("a", "selectAll:"),
    ]
    for (letter, action) in edit {
      let item = menu.items[1].submenu!.addItem(
        withTitle: letter, action: NSSelectorFromString(action), keyEquivalent: letter)
      item.target = target
    }
    for (letter, _) in edit { assertLeftAlone(key(letter), "Cmd+\(letter)") }
  }

  /// The keys that start an accent with Option on the keyboard layout in use,
  /// asked of the layout itself, apart from the app and its text input.
  private func accentKeys() throws -> [UInt16] {
    let source = try XCTUnwrap(TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue())
    let pointer = try XCTUnwrap(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData))
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    return data.withUnsafeBytes { bytes in
      let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress!
      return (UInt16(0)..<50).filter { code in
        var state: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        UCKeyTranslate(
          layout, code, UInt16(kUCKeyActionDown), UInt32(optionKey >> 8), UInt32(LMGetKbdType()),
          0, &state, 8, &length, &characters)
        return state != 0
      }
    }
  }

  /// Real key events, through the app and macOS's own text input, as when a
  /// person types: an Option accent (Option+E, for one), then the Cmd key.
  /// Only which window has the keyboard is made up, as none here is shown.
  func testRealKeysThroughTheApp() throws {
    let window = KeyWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.pendingAccentKeys = keys
    window.contentView!.addSubview(view)
    XCTAssertTrue(window.makeFirstResponder(view))
    try withRealKeys(in: window) { press in
      let dead = try accentKeys()
      try XCTSkipIf(dead.isEmpty, "this keyboard layout has no Option accent")
      for deadKey in dead {
        for (letter, name) in [("q", "quit"), ("w", "close"), ("h", "hide"), ("m", "minimise")] {
          let what = "Option key \(deadKey), then Cmd+\(letter)"
          (view.text, view.marked, view.keysTaken) = ("caf", "", 0)
          (target.done, target.textWhenDone) = ([], [])
          view.realContext!.activate()
          try press(deadKey, .maskAlternate)
          // Not a skip: the layout has an accent here, so no accent means that
          // this test no longer reaches the text input (the private names in
          // KeyApp and KeyWindow) and proves nothing.
          guard view.hasMarkedText() else { return XCTFail("\(what): no accent is pending") }
          let accent = view.marked

          try press(keyCode(letter), .maskCommand)
          XCTAssertEqual(target.done, [name], "\(what): the first press")
          XCTAssertEqual(target.textWhenDone, ["caf" + accent], "\(what): the accent is kept")
          XCTAssertEqual(view.keysTaken, 0, "\(what): Flutter must not get the key as well")
          XCTAssertFalse(view.hasMarkedText(), what)

          // Nothing of the accent is left to join the next letter.
          try press(keyCode("a"), [])
          XCTAssertEqual(view.text, "caf" + accent + "a", "\(what), then a")
          XCTAssertEqual(target.done, [name], "\(what): once")
        }
      }
    }
  }

  /// Sends real key events through the app to [window], which is not shown.
  private func withRealKeys(
    in window: NSWindow, _ body: ((UInt16, CGEventFlags) throws -> Void) throws -> Void
  ) throws {
    view.realContext = NSTextInputContext(client: view)
    let app = NSApplication.shared
    let (appClass, appMenu): (AnyClass, NSMenu?) = (object_getClass(app)!, app.mainMenu)
    app.mainMenu = menu  // A key that gets past the window ends here.
    object_setClass(app, KeyApp.self)
    windowWithKeyboard = window
    defer {
      windowWithKeyboard = nil
      object_setClass(app, appClass)
      app.mainMenu = appMenu
      view.realContext?.deactivate()
    }
    func press(_ code: UInt16, _ flags: CGEventFlags) throws {
      let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true))
      event.flags = flags
      app.sendEvent(try XCTUnwrap(NSEvent(cgEvent: event)))
    }

    try body(press)
  }

  /// The picker's window. Flutter shows the search field, which takes the
  /// keyboard, while the window changes to the picker's shape; [meanwhile] is
  /// what else Flutter does then.
  private func pickerWindow(searchField: Bool, meanwhile: @escaping () -> Void = {})
    -> (KeyWindow, PickerWindowController)
  {
    let window = KeyWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 632), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.pendingAccentKeys = keys
    let flutter = FlutterViewController()
    window.contentViewController = flutter
    var token: NSObjectProtocol?
    token = NotificationCenter.default.addObserver(
      forName: NSView.frameDidChangeNotification, object: flutter.view, queue: nil
    ) { [unowned self] _ in
      guard let observer = token else { return }
      NotificationCenter.default.removeObserver(observer)
      token = nil
      meanwhile()
      if !searchField { return }
      flutter.view.addSubview(self.view)
      window.makeFirstResponder(self.view)
    }
    return (
      window, PickerWindowController(window: window, viewController: flutter, activateApp: {})
    )
  }

  /// M1.15 F2: showing the picker took the keyboard from its search field. An
  /// accent was then not drawn, and the first Cmd+Q did nothing.
  func testThePickerLeavesTheKeyboardWithItsSearchField() throws {
    let (window, picker) = pickerWindow(searchField: true)
    picker.enterPicker(target: nil)
    XCTAssertTrue(
      window.firstResponder === view, "\(String(describing: window.firstResponder))")
    picker.retakeKeyboard()  // The app the picker came from quit.
    XCTAssertTrue(window.firstResponder === view, "asked for the keyboard again")
    try assertAnAccentThenCmdQQuits(in: window)
  }

  /// Flutter can also show the search field before the window changes. The
  /// change of style drops the keyboard then, and the field gets it back.
  func testASearchFieldThatWasThereFirstGetsTheKeyboardBack() throws {
    let (window, picker) = pickerWindow(searchField: false)
    window.contentViewController!.view.addSubview(view)
    XCTAssertTrue(window.makeFirstResponder(view))
    picker.enterPicker(target: nil)
    XCTAssertTrue(
      window.firstResponder === view, "\(String(describing: window.firstResponder))")
    try assertAnAccentThenCmdQQuits(in: window)
  }

  /// The field that had the keyboard is gone (an editor behind the picker):
  /// Flutter's view gets it, or the search field if there is one by then.
  func testAFieldThatLetGoMeanwhileDoesNotGetTheKeyboardBack() {
    for searchField in [false, true] {
      let editor = TextView()
      let (window, picker) = pickerWindow(
        searchField: searchField, meanwhile: { editor.removeFromSuperview() })
      let flutter = window.contentViewController!.view
      flutter.addSubview(editor)
      XCTAssertTrue(window.makeFirstResponder(editor))
      picker.enterPicker(target: nil)
      XCTAssertTrue(
        window.firstResponder === (searchField ? view : flutter),
        "search field \(searchField): \(String(describing: window.firstResponder))")
      view.removeFromSuperview()
    }
  }

  /// A field that left the window is not even offered the keyboard: what AppKit
  /// does with a view that is in no window is not written down.
  func testAFieldThatLeftTheWindowIsNotGivenTheKeyboard() {
    let editor = TextView()
    var window: KeyWindow!
    let made = pickerWindow(
      searchField: false,
      meanwhile: {
        editor.removeFromSuperview()
        window.asked = []
      })
    window = made.0
    window.contentViewController!.view.addSubview(editor)
    XCTAssertTrue(window.makeFirstResponder(editor))
    made.1.enterPicker(target: nil)
    XCTAssertFalse(window.asked.contains { $0 === editor })
  }

  /// The search field that came meanwhile keeps the keyboard, also when the
  /// field that had it before is still there.
  func testTheFieldBeforeDoesNotTakeTheKeyboardFromTheSearchField() {
    let editor = TextView()
    let (window, picker) = pickerWindow(searchField: true)
    window.contentViewController!.view.addSubview(editor)
    XCTAssertTrue(window.makeFirstResponder(editor))
    picker.enterPicker(target: nil)
    XCTAssertTrue(
      window.firstResponder === view, "\(String(describing: window.firstResponder))")
  }

  /// The toast takes no keys, so it gives no field the keyboard.
  func testTheToastGivesNoFieldTheKeyboard() {
    let (window, picker) = pickerWindow(searchField: false)
    window.contentViewController!.view.addSubview(view)
    XCTAssertTrue(window.makeFirstResponder(view))
    picker.showToast()
    XCTAssertFalse(window.firstResponder === view)
    picker.hideToast()
    XCTAssertTrue(window.firstResponder === window.contentViewController!.view)
  }

  /// The accent is in the field that has the keyboard, and Cmd+Q works at once.
  private func assertAnAccentThenCmdQQuits(in window: NSWindow) throws {
    let dead = try accentKeys()
    try XCTSkipIf(dead.isEmpty, "this keyboard layout has no Option accent")
    try withRealKeys(in: window) { press in
      (view.text, view.marked) = ("", "")
      view.realContext!.activate()
      try press(dead[0], .maskAlternate)
      XCTAssertTrue(view.hasMarkedText(), "the accent is in the search field")
      try press(keyCode("q"), .maskCommand)
      XCTAssertEqual(target.done, ["quit"], "the first press")
    }
  }

  /// Without a text field Flutter's view must get the keyboard, or no key
  /// works in the picker (M1.3 B1).
  func testThePickerGivesFlutterTheKeyboardWhenNoFieldHasIt() {
    let (window, picker) = pickerWindow(searchField: false)
    window.makeFirstResponder(nil)
    picker.enterPicker(target: nil)
    XCTAssertTrue(
      window.firstResponder === window.contentViewController!.view,
      "\(String(describing: window.firstResponder))")
  }

  /// Only a text input keeps the keyboard: any other view that has it gives it
  /// to Flutter's view, or typing would not reach the search field.
  func testThePickerTakesTheKeyboardFromAViewThatTakesNoText() {
    let (window, picker) = pickerWindow(searchField: false)
    picker.enterPicker(target: nil)
    // After the change of shape, which drops the keyboard by itself.
    let other = KeyboardView()
    window.contentViewController!.view.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))
    picker.retakeKeyboard()
    XCTAssertTrue(
      window.firstResponder === window.contentViewController!.view,
      "\(String(describing: window.firstResponder))")
  }

  /// Back from the picker the window changes its style again, and the keyboard
  /// goes to Flutter's view: the text input of the picker's search field, which
  /// is going away, does not keep it.
  func testBackFromThePickerTheSearchFieldDoesNotKeepTheKeyboard() {
    for activate in [true, false] {
      let (window, picker) = pickerWindow(searchField: true)
      picker.enterPicker(target: nil)
      XCTAssertTrue(window.firstResponder === view, "activate \(activate)")
      picker.leavePicker(showManage: true, activate: activate)
      XCTAssertTrue(
        window.firstResponder === window.contentViewController!.view,
        "activate \(activate): \(String(describing: window.firstResponder))")
      view.removeFromSuperview()
    }
  }
}

/// A view that can have the keyboard and takes no text.
private class KeyboardView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

/// The window that has the keyboard in the tests with real keys.
private weak var windowWithKeyboard: NSWindow?

/// AppKit's own questions (private names) about the window that has the
/// keyboard, answered for a window that is not shown in an app that need not be
/// active.
private class KeyApp: NSApplication {
  @objc(_keyWindow) func hasKeyboard() -> NSWindow? { windowWithKeyboard }
  override var keyWindow: NSWindow? { windowWithKeyboard }
  override var isActive: Bool { true }
}
private class KeyWindow: MainFlutterWindow {
  /// What the window was asked to give the keyboard to.
  var asked: [NSResponder?] = []
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    asked.append(responder)
    return super.makeFirstResponder(responder)
  }
  @objc(_hasActiveAppearance) func looksActive() -> Bool { true }
  @objc(_allowsActiveInputContext) func takesText() -> Bool { true }
  // Never shown, also when the picker's code asks for it.
  override func makeKeyAndOrderFront(_ sender: Any?) {}
  override func orderFront(_ sender: Any?) {}
  override func orderFrontRegardless() {}
  override func orderOut(_ sender: Any?) {}
}
