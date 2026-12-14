#!/bin/sh
set -eu

installer=$1
trial=$(mktemp -d "$(dirname "$installer")/install.XXXXXX")
source_app="$trial/Build Products/KeyrillAlpha.app"
methods="$trial/Input Methods"
trap 'chmod u+w "$methods" 2>/dev/null || true; rm -rf "$trial"' EXIT
installed="$methods/KeyrillAlpha.app"
resources=Contents/Resources
binary=Contents/MacOS/KeyrillAlpha
mkdir -p "$source_app/Contents/MacOS" "$source_app/$resources"
cp "$2" "$source_app/Contents/Info.plist"
printf 'int main(void) { return 0; }\n' | clang -x c - -o "$source_app/$binary"
echo old >"$source_app/$resources/obsolete"
codesign --force --sign - --timestamp=none "$source_app"

"$installer" "$source_app" "$methods"
codesign --verify --strict "$installed"
diff -qr "$source_app" "$installed"
original=$(stat -f %i "$installed")

expect_failure() {
  if "$installer" "$1" "$methods" >"$trial/result" 2>&1; then
    echo "Unexpectedly replaced $installed" >&2
    exit 1
  fi
  grep -Fq "$2" "$trial/result" || { cat "$trial/result" >&2; exit 1; }
}

expect_failure "$trial/missing.app" "Could not stage Keyrill"
expect_failure "$installed" "Refusing to replace"
chmod a-x "$source_app/$binary"
expect_failure "$source_app" "Staged Keyrill binary is not executable"
chmod u+x "$source_app/$binary"
mv "$source_app/$binary" "$trial/real"
ln -s "$trial/real" "$source_app/$binary"
expect_failure "$source_app" "Staged Keyrill binary is not executable"
test "$(stat -f %i "$installed")" = "$original"
test -x "$installed/$binary"
unlink "$source_app/$binary"
mv "$trial/real" "$source_app/$binary"
mv "$source_app/$resources/obsolete" "$source_app/$resources/current"
echo new >"$source_app/$resources/current"
expect_failure "$source_app" "signature check failed"
test "$(stat -f %i "$installed")" = "$original"
test "$(cat "$installed/$resources/obsolete")" = old
codesign --verify --strict "$installed"

codesign --force --sign - --timestamp=none "$source_app"
if [ "$(id -u)" != 0 ]; then
  chmod u-w "$methods"
  expect_failure "$source_app" "Installing Keyrill"
  chmod u+w "$methods"
  test "$(stat -f %i "$installed")" = "$original"
  codesign --verify --strict "$installed"
fi
"$installer" "$source_app" "$methods"
test -x "$installed/$binary"
test ! -e "$installed/$resources/obsolete"
test "$(cat "$installed/$resources/current")" = new
codesign --verify --strict "$installed"
diff -qr "$source_app" "$installed"

mv "$installed" "$trial/other.app"
ln -s "$trial/other.app" "$installed"
expect_failure "$source_app" "Refusing to replace"
test -L "$installed"
diff -qr "$source_app" "$trial/other.app"
unlink "$installed"
mkdir "$installed"
echo unrelated >"$installed/keep"
expect_failure "$source_app" "Refusing to replace"
test "$(cat "$installed/keep")" = unrelated
echo "macOS bundle installation tests passed"
