#import <AppKit/AppKit.h>
#import <Security/Security.h>

#include <cerrno>
#include <cstdio>
#include <sys/stat.h>

static bool isKeyrill(NSURL *bundle) {
  struct stat info;
  if (lstat(bundle.fileSystemRepresentation, &info) || !S_ISDIR(info.st_mode))
    return false;
  NSURL *plist = [bundle URLByAppendingPathComponent:@"Contents/Info.plist"];
  NSDictionary *properties = [NSDictionary dictionaryWithContentsOfURL:plist error:nil];
  return [properties[@"CFBundleIdentifier"] isEqual:@KR_BUNDLE_IDENTIFIER] &&
         [properties[@"CFBundleExecutable"] isEqual:@"KeyrillAlpha"];
}

static bool validSignature(NSURL *bundle) {
  SecStaticCodeRef code = nullptr;
  OSStatus result =
      SecStaticCodeCreateWithPath((__bridge CFURLRef)bundle, kSecCSDefaultFlags, &code);
  if (result == errSecSuccess) {
    result = SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures,
                                        nullptr);
    CFRelease(code);
  }
  if (result != errSecSuccess)
    fprintf(stderr, "Staged Keyrill signature check failed (%d)\n", (int)result);
  return result == errSecSuccess;
}

static bool sameDirectory(NSURL *url, const struct stat &expected) {
  struct stat current;
  return url && !lstat(url.fileSystemRepresentation, &current) &&
         current.st_dev == expected.st_dev && current.st_ino == expected.st_ino;
}

static bool stopServer(const struct stat &installed) {
  for (NSRunningApplication *app in
       [NSRunningApplication runningApplicationsWithBundleIdentifier:@KR_BUNDLE_IDENTIFIER]) {
    if (!sameDirectory(app.bundleURL, installed))
      continue;
    if (![app terminate] && !app.terminated)
      return false;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!app.terminated && deadline.timeIntervalSinceNow > 0)
      [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (!app.terminated)
      return false;
  }
  return true;
}

static int install(NSURL *source, NSURL *parent) {
  NSFileManager *files = NSFileManager.defaultManager;
  NSError *error = nil;
  if (![files createDirectoryAtURL:parent
          withIntermediateDirectories:YES
                           attributes:nil
                                error:&error]) {
    fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    return 1;
  }
  NSURL *destination = [parent URLByAppendingPathComponent:@"KeyrillAlpha.app" isDirectory:YES];
  struct stat installed;
  bool update = !lstat(destination.fileSystemRepresentation, &installed);
  if ((!update && errno != ENOENT) ||
      (update && (!isKeyrill(destination) || sameDirectory(source, installed)))) {
    fprintf(stderr, "Refusing to replace %s\n", destination.fileSystemRepresentation);
    return 1;
  }

  NSURL *work = [files URLForDirectory:NSItemReplacementDirectory
                              inDomain:NSUserDomainMask
                     appropriateForURL:parent
                                create:YES
                                 error:&error];
  if (!work) {
    fprintf(stderr, "%s\n", error.localizedDescription.UTF8String);
    return 1;
  }
  NSURL *staged = [work URLByAppendingPathComponent:@"KeyrillAlpha.app" isDirectory:YES];
  bool cleanup = true;
  @try {
    if (![files copyItemAtURL:source toURL:staged error:&error]) {
      fprintf(stderr, "Could not stage Keyrill: %s\n", error.localizedDescription.UTF8String);
      return 1;
    }
    if (!isKeyrill(staged)) {
      fprintf(stderr, "Expected a Keyrill Alpha bundle\n");
      return 1;
    }
    // A valid signature survives removal of the executable bits.
    NSURL *binary = [staged URLByAppendingPathComponent:@"Contents/MacOS/KeyrillAlpha"];
    struct stat info;
    if (lstat(binary.fileSystemRepresentation, &info) || !S_ISREG(info.st_mode) ||
        ![files isExecutableFileAtPath:binary.path]) {
      fprintf(stderr, "Staged Keyrill binary is not executable\n");
      return 1;
    }
    if (!validSignature(staged))
      return 1;
    if (update && !stopServer(installed)) {
      fprintf(stderr, "Could not quit the installed Keyrill server\n");
      return 1;
    }
    if (update && !sameDirectory(destination, installed)) {
      fprintf(stderr, "Keyrill changed during the update\n");
      return 1;
    }
    if (renamex_np(staged.fileSystemRepresentation, destination.fileSystemRepresentation,
                   update ? RENAME_SWAP : RENAME_EXCL)) {
      perror("Installing Keyrill");
      return 1;
    }
    // A concurrent rename can still win between the identity check and the swap.
    if (update && !sameDirectory(staged, installed)) {
      cleanup = false;
      fprintf(stderr,
              "Keyrill installed, but another update raced the swap. Displaced bundle kept at %s\n",
              staged.fileSystemRepresentation);
      return 1;
    }
    return 0;
  } @finally {
    if (cleanup && ![files removeItemAtURL:work error:&error])
      fprintf(stderr, "Could not clean up %s: %s\n", work.fileSystemRepresentation,
              error.localizedDescription.UTF8String);
  }
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc != 3 || !*argv[1] || !*argv[2]) {
      fprintf(stderr, "usage: install_bundle KeyrillAlpha.app input-methods-directory\n");
      return 2;
    }
    return install([NSURL fileURLWithPath:@(argv[1]) isDirectory:YES],
                   [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES]);
  }
}
