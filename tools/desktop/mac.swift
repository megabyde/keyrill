// Only the test driver in the disposable macOS guest invokes this executable.
import Cocoa
import Carbon

func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name, &value) == .success else { return nil }
    return value
}

func field(_ app: NSRunningApplication) -> AXUIElement? {
    guard !IsSecureEventInputEnabled(), !app.isTerminated,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
          let value = attribute(AXUIElementCreateApplication(app.processIdentifier),
                                kAXFocusedUIElementAttribute as CFString),
          CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let target = value as! AXUIElement
    guard attribute(target, kAXRoleAttribute as CFString) as? String == "AXTextArea",
          attribute(target, kAXSubroleAttribute as CFString) as? String != "AXSecureTextField"
    else { return nil }
    return target
}

func matches(_ target: AXUIElement, _ text: String) -> Bool {
    var range = CFRange()
    guard attribute(target, kAXValueAttribute as CFString) as? String == text,
          let value = attribute(target, kAXSelectedTextRangeAttribute as CFString),
          CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetValue(value as! AXValue, .cfRange, &range) else { return false }
    return range.location == text.utf16.count && range.length == 0
}

let args = CommandLine.arguments
let share = "/Volumes/My Shared Files/fixture/"
var model = [CChar](repeating: 0, count: 128)
var size = model.count
guard args.count == 4,
      sysctlbyname("hw.model", &model, &size, nil, 0) == 0,
      String(cString: model).hasPrefix("VirtualMac"),
      args[1].hasPrefix("keyrill-focus-"),
      (try? String(contentsOfFile: share + "guest-id", encoding: .utf8)) == args[1],
      FileManager.default.fileExists(atPath: share + "desktop"),
      AXIsProcessTrusted(), CGPreflightPostEventAccess(),
      let app = NSWorkspace.shared.frontmostApplication,
      let bundle = ["editor": "com.apple.TextEdit", "browser": "com.apple.Safari"][args[2]],
      app.bundleIdentifier == bundle, let target = field(app) else { exit(2) }

guard let rawSeed = try? String(contentsOfFile: share + "timing", encoding: .utf8),
      let seed = UInt16(rawSeed) else { exit(2) }
var timing = UInt32(seed)

func key(_ code: CGKeyCode, _ flags: CGEventFlags = [], rapid: Bool = false) {
    guard let current = field(app), CFEqual(current, target),
          let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    else { exit(3) }
    down.flags = flags
    up.flags = flags
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    timing = (25173 * timing + 13849) % 65536
    if !rapid { usleep(seed == 0 ? 50000 : (5 + timing % 96) * 1000) }
}

let word = [kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_B, kVK_ANSI_D, kVK_ANSI_T, kVK_ANSI_N, kVK_Space]
let initial = FileManager.default.fileExists(atPath: share + "automatic") ? "привет" : "ghbdtn привет x"
let prefix = args[3].hasPrefix("resume-") ? initial + " цщкдв" : initial
// Both clients have just reversed two Russian words. Keep that entire prefix.
let commands = initial + " цщкдв цщкдв "
let kept = commands + "ghbdtn "
let escaped = kept + "ghbdtn "
let expected: String
switch args[3] {
case "correction":
    guard matches(target, "") else { exit(4) }
    for code in word {
        key(CGKeyCode(code))
    }
    expected = "привет "
case "reversal":
    guard matches(target, "привет ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = "ghbdtn "
case "partial":
    guard matches(target, "ghbdtn ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_X))
    expected = "ghbdtn x"
case "erase":
    guard matches(target, "ghbdtn x") else { exit(4) }
    key(CGKeyCode(kVK_Delete))
    expected = "ghbdtn "
case "burst":
    guard matches(target, "ghbdtn ") else { exit(4) }
    for code in word + [kVK_ANSI_X] { key(CGKeyCode(code), rapid: true) }
    expected = prefix
case "late-reversal":
    guard matches(target, prefix) else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = prefix
case "finish":
    guard matches(target, prefix + " ") else { exit(4) }
    key(CGKeyCode(kVK_RightArrow))
    expected = prefix + " "
case "refocus":
    expected = prefix + " "
case "separator":
    guard matches(target, prefix) else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = prefix + " "
case "ru-first", "resume-ru-first":
    guard matches(target, prefix + " ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_W))
    expected = prefix + " ц"
case "ru-letters", "resume-ru-letters":
    guard matches(target, prefix + " ц") else { exit(4) }
    for code in [kVK_ANSI_O, kVK_ANSI_R, kVK_ANSI_L, kVK_ANSI_D] {
        key(CGKeyCode(code))
    }
    expected = prefix + " цщкдв"
case "ru", "resume-ru":
    guard matches(target, prefix + " цщкдв") else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = prefix + " world "
case "en-first":
    guard matches(target, prefix + " world ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_W))
    expected = prefix + " world w"
case "restored":
    expected = prefix + " цщкдв "
case "ru-reversal", "resume-ru-reversal":
    guard matches(target, prefix + " world ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = prefix + " цщкдв "
case "typed":
    guard matches(target, commands) else { exit(4) }
    for code in word.dropLast() { key(CGKeyCode(code)) }
    expected = commands + "ghbdtn"
case "converted":
    guard matches(target, commands + "ghbdtn") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_K), [.maskControl, .maskAlternate])
    expected = commands + "привет"
case "undo-manual":
    guard matches(target, commands + "привет") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = commands + "ghbdtn"
case "kept":
    guard matches(target, commands + "ghbdtn") else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = kept
case "typo":
    guard matches(target, kept) else { exit(4) }
    for code in word.dropLast(2) { key(CGKeyCode(code)) }
    key(CGKeyCode(kVK_ANSI_T))
    expected = kept + "ghbdtt"
case "shortened":
    guard matches(target, kept + "ghbdtt") else { exit(4) }
    key(CGKeyCode(kVK_Delete))
    expected = kept + "ghbdt"
case "repaired":
    guard matches(target, kept + "ghbdt") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_N))
    expected = kept + "ghbdtn"
case "corrected":
    guard matches(target, kept + "ghbdtn") else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = kept + "привет "
case "escaped":
    guard matches(target, kept + "привет ") else { exit(4) }
    key(CGKeyCode(kVK_Escape))
    expected = escaped
case "late-after-escape":
    guard matches(target, escaped) else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = escaped
case "split-start":
    guard matches(target, escaped) else { exit(4) }
    for code in word.prefix(3) { key(CGKeyCode(code)) }
    expected = escaped + "ghb"
case "split-other":
    guard matches(target, escaped) else { exit(4) }
    for code in word { key(CGKeyCode(code)) }
    expected = escaped + "привет "
case "split-returned":
    expected = escaped + "ghb"
case "split-word":
    guard matches(target, escaped + "ghb") else { exit(4) }
    for code in word.dropFirst(3).dropLast() { key(CGKeyCode(code)) }
    expected = escaped + "ghbdtn"
case "split-literal":
    guard matches(target, escaped + "ghbdtn") else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = escaped + "ghbdtn "
case "split-next":
    guard matches(target, escaped + "ghbdtn ") else { exit(4) }
    for code in word { key(CGKeyCode(code)) }
    expected = escaped + "ghbdtn привет "
case "split-other-restored":
    expected = escaped + "привет "
default: exit(2)
}

// Observe the complete document and selection twice. Never replay an uncertain key.
var count = 0
for _ in 0..<50 {
    usleep(100000)
    guard let current = field(app), CFEqual(current, target) else { exit(3) }
    count = matches(target, expected) ? count + 1 : 0
    if count == 2 { exit(0) }
}
// Report only a classification, never the contents of the field.
if let current = field(app), CFEqual(current, target),
   let value = attribute(target, kAXValueAttribute as CFString) as? String {
    if value == expected { print("selection mismatch or unstable result") }
    else if value == prefix + " w" || value == prefix + " world" { print("English layout still active") }
    else if value == prefix + " цщкдв " { print("uncorrected Russian input") }
    else if value == prefix || value == prefix + " " { print("no new input") }
    else if value == prefix + "  " { print("duplicate space") }
    else if value == prefix + "x " { print("duplicate final letter") }
    else if !value.hasPrefix(prefix) { print("prefix mismatch") }
    else { print("unexpected suffix") }
}
exit(5)
