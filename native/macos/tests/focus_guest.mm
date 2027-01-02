// The VM test driver runs this only in a disposable macOS guest.
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <Cocoa/Cocoa.h>
#include <cstdio>
#include <cstring>
#include <sys/sysctl.h>

static id attr(id element, CFStringRef key) {
  CFTypeRef result = nullptr;
  if (AXUIElementCopyAttributeValue((__bridge AXUIElementRef)element, key, &result) !=
      kAXErrorSuccess)
    return nil;
  return CFBridgingRelease(result);
}

// Only the Keyboard sheet for this test helper in the disposable guest. Never request
// Accessibility access or interact with another alert.
static bool confirmSource() {
  NSRunningApplication *a =
      [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.systempreferences"]
          .firstObject;
  if (!a)
    return false;
  id ax = CFBridgingRelease(AXUIElementCreateApplication(a.processIdentifier));
  for (id w in attr(ax, kAXWindowsAttribute)) {
    if (![attr(w, kAXTitleAttribute) isEqual:@"Keyboard"])
      continue;
    for (id sheet in attr(w, kAXChildrenAttribute)) {
      if (![attr(sheet, kAXRoleAttribute) isEqual:@"AXSheet"])
        continue;
      BOOL matches = NO;
      id button = nil;
      for (id item in attr(sheet, kAXChildrenAttribute)) {
        if ([attr(item, kAXRoleAttribute) isEqual:@"AXStaticText"] &&
            [attr(item, kAXValueAttribute)
                isEqual:@"Allow “focus_guest” to enable “Keyrill Alpha”?"])
          matches = YES;
        if ([attr(item, kAXRoleAttribute) isEqual:@"AXButton"] &&
            [attr(item, kAXIdentifierAttribute) isEqual:@"action-button-1"] &&
            [attr(item, kAXDescriptionAttribute) isEqual:@"Allow"])
          button = item;
      }
      if (matches && button) {
        // The caller verifies the enabled parent independently through TIS.
        AXUIElementPerformAction((__bridge AXUIElementRef)button, kAXPressAction);
        return true;
      }
    }
  }
  return false;
}

static NSString *const parent = @KR_BUNDLE_IDENTIFIER;

static NSString *identifier(TISInputSourceRef source) {
  return source ? (__bridge NSString *)TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
                : nil;
}

static int change(NSString *name, bool enable) {
  NSDictionary *filter = @{(__bridge NSString *)kTISPropertyInputSourceID : name};
  CFArrayRef sources = TISCreateInputSourceList((__bridge CFDictionaryRef)filter, true);
  int status = 3;
  if (sources && CFArrayGetCount(sources) == 1) {
    auto source = (TISInputSourceRef)CFArrayGetValueAtIndex(sources, 0);
    auto bundle = (CFStringRef)TISGetInputSourceProperty(source, kTISPropertyBundleID);
    auto kind = (CFStringRef)TISGetInputSourceProperty(source, kTISPropertyInputSourceType);
    auto expected =
        [name isEqual:parent] ? kTISTypeKeyboardInputMethodModeEnabled : kTISTypeKeyboardInputMode;
    if (bundle && CFEqual(bundle, (__bridge CFStringRef)parent) && kind &&
        CFEqual(kind, expected)) {
      status = enable ? 0 : TISSelectInputSource(source);
      if (enable &&
          TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) != kCFBooleanTrue)
        status = TISEnableInputSource(source);
    }
  }
  if (sources)
    CFRelease(sources);
  if (status)
    std::fprintf(stderr, "%s %s failed (%d)\n", enable ? "enable" : "select", name.UTF8String,
                 status);
  return status;
}

// The system input menu is the only menu this disposable guest may operate.
static bool selectFromMenu(NSString *title) {
  if (!AXIsProcessTrusted() || IsSecureEventInputEnabled())
    return false;
  NSArray *agents =
      [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.TextInputMenuAgent"];
  std::fprintf(stderr, "input agents %lu\n", (unsigned long)agents.count);
  if (agents.count != 1)
    return false;
  NSRunningApplication *agent = agents.firstObject;
  id ax = CFBridgingRelease(AXUIElementCreateApplication(agent.processIdentifier));
  id bar = attr(ax, kAXExtrasMenuBarAttribute);
  if (!bar)
    return false;
  NSArray *items = attr(bar, kAXChildrenAttribute);
  std::fprintf(stderr, "input menu items %lu\n", (unsigned long)items.count);
  if (items.count != 1 || ![attr(items.firstObject, kAXRoleAttribute) isEqual:@"AXMenuBarItem"])
    return false;
  id item = items.firstObject;
  AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)item, 0.4f);
  AXError opened = AXUIElementPerformAction((__bridge AXUIElementRef)item, kAXPressAction);
  std::fprintf(stderr, "open input menu %d\n", (int)opened);
  if (opened != kAXErrorSuccess && opened != kAXErrorCannotComplete)
    return false;
  for (int attempt = 0; attempt < 30; ++attempt) {
    [NSThread sleepForTimeInterval:0.1];
    for (id menu in attr(item, kAXChildrenAttribute)) {
      if (![attr(menu, kAXRoleAttribute) isEqual:@"AXMenu"])
        continue;
      id match = nil;
      for (id row in attr(menu, kAXChildrenAttribute)) {
        NSString *label = attr(row, kAXTitleAttribute);
        if (attempt == 0 || attempt == 10) {
          bool known = [label hasPrefix:@"Keyrill"] || [label hasPrefix:parent];
          std::fprintf(stderr, "row %s\n", known ? label.UTF8String : "other");
        }
        if ([attr(row, kAXRoleAttribute) isEqual:@"AXMenuItem"] && [label isEqual:title]) {
          if (match)
            return false;
          match = row;
        }
      }
      if (match && !IsSecureEventInputEnabled()) {
        AXError result = AXUIElementPerformAction((__bridge AXUIElementRef)match, kAXPressAction);
        std::fprintf(stderr, "select input mode %d\n", (int)result);
        return result == kAXErrorSuccess || result == kAXErrorCannotComplete;
      }
    }
  }
  return false;
}

// Only Safari's address field in the guest. Never read its value or send a shortcut.
static id addressField(NSRunningApplication *front) {
  if (![front.bundleIdentifier isEqual:@"com.apple.Safari"] || !AXIsProcessTrusted() ||
      IsSecureEventInputEnabled())
    return nil;
  id ax = CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
  id window = attr(ax, kAXFocusedWindowAttribute);
  if (!window || ![attr(window, kAXSubroleAttribute) isEqual:@"AXStandardWindow"])
    return nil;
  id found = nil;
  for (id toolbar in attr(window, kAXChildrenAttribute)) {
    if (![attr(toolbar, kAXRoleAttribute) isEqual:@"AXToolbar"])
      continue;
    for (id group in attr(toolbar, kAXChildrenAttribute)) {
      for (id field in attr(group, kAXChildrenAttribute)) {
        if ([attr(field, kAXRoleAttribute) isEqual:@"AXTextField"] &&
            [attr(field, kAXIdentifierAttribute) isEqual:@"WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"] &&
            ![attr(field, kAXSubroleAttribute) isEqual:@"AXSecureTextField"]) {
          if (found)
            return nil;
          found = field;
        }
      }
    }
  }
  return found;
}

static bool isAddressFocused(NSRunningApplication *front, id field) {
  if (!field)
    return false;
  id ax = CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
  id focused = attr(ax, kAXFocusedUIElementAttribute);
  return focused && CFEqual((__bridge CFTypeRef)focused, (__bridge CFTypeRef)field) &&
         [attr(field, kAXFocusedAttribute) boolValue];
}

int main(int argc, const char **argv) {
  @autoreleasepool {
    char model[128] = {};
    size_t length = sizeof(model);
    if (argc != 2 || sysctlbyname("hw.model", model, &length, nullptr, 0) ||
        std::strncmp(model, "VirtualMac", 10) != 0 || IsSecureEventInputEnabled() ||
        ![NSFileManager.defaultManager
            fileExistsAtPath:@"/Volumes/My Shared Files/fixture/guest-id"]) {
      std::fprintf(stderr, "requires an unlocked disposable Apple Silicon guest\n");
      return 2;
    }
    NSString *operation = @(argv[1]);
    NSString *en = [parent stringByAppendingString:@".English"];
    NSString *ru = [parent stringByAppendingString:@".Russian"];
    NSURL *app =
        [NSURL fileURLWithPath:[NSHomeDirectory() stringByAppendingPathComponent:
                                                      @"Library/Input Methods/KeyrillAlpha.app"]];
    if (![[NSBundle bundleWithURL:app].bundleIdentifier isEqual:parent])
      return 3;
    if ([operation isEqual:@"enabled"] || [operation isEqual:@"confirm"]) {
      NSDictionary *filter = @{(__bridge NSString *)kTISPropertyInputSourceID : parent};
      CFArrayRef list = TISCreateInputSourceList((__bridge CFDictionaryRef)filter, false);
      bool enabled = list && CFArrayGetCount(list) == 1;
      if (list)
        CFRelease(list);
      if (enabled)
        return 0;
      if (!AXIsProcessTrusted())
        return 2;
      if ([operation isEqual:@"confirm"] && confirmSource())
        return 5;
      return 4;
    }
    if ([operation isEqual:@"register"]) {
      OSStatus status = TISRegisterInputSource((__bridge CFURLRef)app);
      if (status)
        std::fprintf(stderr, "TISRegisterInputSource failed (%d)\n", status);
      return status != noErr;
    }
    if ([operation isEqual:@"enable"])
      return change(parent, true) != 0;
    if ([operation isEqual:@"modes"])
      return change(en, true) || change(ru, true);
    if ([operation isEqual:@"menu-EN"] || [operation isEqual:@"menu-RU"])
      return !selectFromMenu([operation isEqual:@"menu-EN"] ? @"Keyrill EN" : @"Keyrill RU");
    if ([operation isEqual:@"EN"] || [operation isEqual:@"RU"])
      return change([operation isEqual:@"EN"] ? en : ru, false) != 0;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if ([operation isEqual:@"address"]) {
      id field = addressField(front);
      if (!field || IsSecureEventInputEnabled() ||
          NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier !=
              front.processIdentifier)
        return 7;
      if (isAddressFocused(front, field))
        return 0;
      return AXUIElementSetAttributeValue((__bridge AXUIElementRef)field, kAXFocusedAttribute,
                                          kCFBooleanTrue) != kAXErrorSuccess;
    }
    if (![operation isEqual:@"status"])
      return 2;

    NSArray<NSRunningApplication *> *servers =
        [NSRunningApplication runningApplicationsWithBundleIdentifier:parent];
    NSRunningApplication *server = servers.firstObject;
    if (servers.count > 1 || (server && ![server.bundleURL.URLByResolvingSymlinksInPath.path
                                            isEqual:app.URLByResolvingSymlinksInPath.path])) {
      std::fprintf(stderr, "wrong server identity\n");
      return 4;
    }
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    if (!current)
      return 3;
    NSString *source = identifier(current);
    if (TISGetInputSourceProperty(current, kTISPropertyInputSourceIsSelected) != kCFBooleanTrue)
      source = nil;
    const char *mode = [source isEqual:en] ? "EN" : [source isEqual:ru] ? "RU" : "other";
    const char *host = "other";
    if ([front.bundleIdentifier isEqual:@"com.apple.Safari"])
      host = isAddressFocused(front, addressField(front)) ? "address" : "browser";
    if ([front.bundleIdentifier isEqual:@"com.apple.TextEdit"] && AXIsProcessTrusted()) {
      id editor = CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
      id field = attr(editor, kAXFocusedUIElementAttribute);
      if (field && [attr(field, kAXRoleAttribute) isEqual:@"AXTextArea"])
        host = "editor";
    }
    std::printf("%s %s %d\n", host, mode, server.processIdentifier);
    CFRelease(current);
    return 0;
  }
}
