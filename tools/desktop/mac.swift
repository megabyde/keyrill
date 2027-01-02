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
let prefix = "ghbdtn привет x"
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
case "switch":
    guard matches(target, prefix + " ") else { exit(4) }
    // The system source picker needs an actual modifier transition.
    guard let control = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Control), keyDown: true),
          let release = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Control), keyDown: false),
          let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: true),
          let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Space), keyDown: false)
    else { exit(3) }
    for event in [control, down, up] {
        if event === down {
            guard let current = field(app), CFEqual(current, target) else {
                release.flags = []
                release.post(tap: .cghidEventTap)
                exit(3)
            }
        }
        event.flags = [.maskControl]
        event.post(tap: .cghidEventTap)
        usleep(35000)
    }
    release.flags = []
    release.post(tap: .cghidEventTap)
    expected = prefix + " "
case "refocus":
    expected = prefix + " "
case "separator":
    guard matches(target, prefix) else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = prefix + " "
case "ru-letters":
    guard matches(target, prefix + " ") else { exit(4) }
    for code in [kVK_ANSI_W, kVK_ANSI_O, kVK_ANSI_R, kVK_ANSI_L, kVK_ANSI_D] {
        key(CGKeyCode(code))
    }
    expected = prefix + " цщкдв"
case "ru":
    guard matches(target, prefix + " цщкдв") else { exit(4) }
    key(CGKeyCode(kVK_Space))
    expected = prefix + " world "
case "restored":
    expected = prefix + " цщкдв "
case "ru-reversal":
    guard matches(target, prefix + " world ") else { exit(4) }
    key(CGKeyCode(kVK_ANSI_Z), [.maskControl, .maskAlternate])
    expected = prefix + " цщкдв "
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
    else if value == prefix + " world" { print("English layout still active") }
    else if value == prefix + " цщкдв " { print("uncorrected Russian input") }
    else if value == prefix || value == prefix + " " { print("no new input") }
    else if value == prefix + "  " { print("duplicate space") }
    else if value == prefix + "x " { print("duplicate final letter") }
    else if !value.hasPrefix(prefix) { print("prefix mismatch") }
    else { print("unexpected suffix") }
}
exit(5)
