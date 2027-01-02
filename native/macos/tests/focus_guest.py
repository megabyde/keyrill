"""Guest half of the TextEdit and Safari source persistence test."""

import hashlib
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

root = Path(__file__).resolve().parent
app = Path.home() / "Library/Input Methods/KeyrillAlpha.app"
probe = root / "focus_guest"
focused = threading.Event()
lost_focus = threading.Event()
key_down = threading.Event()
document = "unknown"
automatic = (root / "automatic").exists()


def output(*args):
    return subprocess.check_output(args, text=True, timeout=15).strip()


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        global document
        body = b""
        if self.path == "/":
            body = """<!doctype html><meta charset=utf-8>
<title>Keyrill VM</title><textarea autofocus spellcheck=false></textarea>
<script>
const field = document.querySelector('textarea');
let pending = Promise.resolve();
const signal = () => {
    const path = document.hasFocus() && document.activeElement === field ? '/focus' : '/blur';
    pending = pending.then(() => fetch(path, {cache:'no-store'}));
};
window.addEventListener('focus',signal,true);
window.addEventListener('blur',signal,true);
// Report only fixed fixture states. Never send the field value or the keys.
const prefix = 'ghbdtn привет x ';
const cases = new Map([
    [prefix, 'separator'],
    [prefix + 'ц', 'ru-first'],
    [prefix + 'w', 'en-first'],
    [prefix + 'цщкдв', 'ru-letters'],
    [prefix + 'world ', 'ru'],
    [prefix + 'world w', 'en-next'],
    [prefix + 'цщкдв ', 'ru-reversal'],
]);
let last;
function observe() {
    const end = field.value.length;
    const state = field.selectionStart === end && field.selectionEnd === end
        ? cases.get(field.value) || 'other' : 'selection';
    if (state !== last) {
        last = state;
        pending = pending.then(() => fetch('/state/' + state, {cache:'no-store'}));
    }
}
field.addEventListener('keydown', () => {
    pending = pending.then(() => fetch('/keydown', {cache:'no-store'}));
});
field.addEventListener('input', observe);
document.addEventListener('selectionchange', observe);
field.focus();
signal();
</script>"""
            if automatic:
                body = body.replace("ghbdtn привет x ", "привет ")
            body = body.encode()
        elif self.path == "/keydown":
            key_down.set()
        elif self.path == "/focus":
            focused.set()
        elif self.path == "/blur":
            focused.clear()
            lost_focus.set()
        elif self.path in {
            "/state/separator", "/state/ru-letters", "/state/ru", "/state/ru-reversal",
            "/state/ru-first", "/state/en-first", "/state/en-next", "/state/selection", "/state/other",
        }:
            document = self.path.split("/")[-1]
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


def stable(host, expected=None, *, timeout=12):
    deadline = time.monotonic() + timeout
    # Require consecutive samples after the browser and WindowServer agree on focus.
    previous = None
    count = 0
    while time.monotonic() < deadline:
        state = output(probe, "status").split()
        front, source, pid = state
        if previous != state:
            print(" ".join(state), flush=True)
            previous = state
            count = 0
        if (
            front == host
            and focused.is_set() == (host == "browser")
            and (expected is None or (expected == source and pid != "0"))
        ):
            count += 1
            if count == 4:
                return source, pid
        else:
            count = 0
        time.sleep(0.1)
    raise RuntimeError(
        f"setup failed: expected {host} {expected}, last {previous}, page focused={focused.is_set()}"
    )


def main():
    if (
        root != Path("/Volumes/My Shared Files/fixture")
        or len(sys.argv) != 2
        or not sys.argv[1].startswith("keyrill-focus-")
        or (root / "guest-id").read_text() != sys.argv[1]
    ):
        raise RuntimeError("start the test with ./tools/verify macos-focus")
    if (
        not output("sysctl", "-n", "hw.model").startswith("VirtualMac")
        or output("launchctl", "managername") != "Aqua"
    ):
        raise RuntimeError("requires a disposable macOS guest with an Aqua login")
    if (
        app.exists()
        or app.is_symlink()
        or any(
            subprocess.run(["pgrep", "-x", p], check=False, stdout=subprocess.DEVNULL).returncode
            != 1
            for p in ("Safari", "TextEdit", "KeyrillAlpha")
        )
    ):
        raise RuntimeError("requires a clean guest")
    print(output("sw_vers"), flush=True)
    with tempfile.TemporaryDirectory() as tmp, HTTPServer(("127.0.0.1", 0), Page) as server:
        archive = root / "KeyrillAlpha.zip"
        print("archive", hashlib.sha256(archive.read_bytes()).hexdigest(), flush=True)
        app.parent.mkdir(parents=True, exist_ok=True)
        output("ditto", "-x", "-k", archive, app.parent)
        if not app.is_dir() or app.is_symlink():
            raise RuntimeError("expected KeyrillAlpha.app")
        output("codesign", "--verify", "--strict", app)
        print(
            "executable",
            hashlib.sha256((app / "Contents/MacOS/KeyrillAlpha").read_bytes()).hexdigest(),
            flush=True,
        )
        for app_name in ("Finder", "Dock"):
            for _ in range(60):
                if (
                    subprocess.run(
                        ["pgrep", "-x", app_name], check=False, stdout=subprocess.DEVNULL
                    ).returncode
                    == 0
                ):
                    break
                time.sleep(0.25)
            else:
                raise RuntimeError("desktop not ready")
        # Wait for a responsive desktop and a focused text field before opening Keyboard settings.
        threading.Thread(target=server.serve_forever, daemon=True).start()
        output("open", "-b", "com.apple.Safari", f"http://127.0.0.1:{server.server_port}/")
        # Cold Safari launch can take most of the normal focus timeout.
        stable("browser", timeout=45)
        desktop = root / "desktop"
        if desktop.exists():
            domain = "org.keyrill.inputmethod.alpha"
            output("defaults", "write", domain, "AutomaticCorrectionEnabled", "-bool", "true")
            output("defaults", "write", domain, "AutomaticInputSourceSwitchingEnabled",
                   "-bool", "true" if automatic else "false")
        stages = root / "stages"
        stages.touch()
        output(probe, "register")
        output(probe, "enable")
        # System Settings can still be waiting for confirmation after TISEnableInputSource returns.
        deadline = time.monotonic() + 45
        operation = "confirm"
        while time.monotonic() < deadline:
            result = subprocess.run([probe, operation], timeout=20, check=False)
            if result.returncode == 0:
                break
            if result.returncode == 5:
                operation = "enabled"
            elif result.returncode != 4:
                raise RuntimeError("guest cannot verify the test input method")
            time.sleep(0.25)
        else:
            raise RuntimeError("parent input method not enabled")
        output(probe, "modes")
        # Fresh registrations can require another login for automatic launch. Start the
        # server in the background so this test measures focus changes in one login.
        output("open", "-g", app)
        output("open", "-b", "com.apple.Safari")
        stable("browser")
        output(probe, "EN")
        started = stable("browser", "EN")
        doc = Path(tmp) / "Keyrill.txt"
        doc.touch()
        output("open", "-b", "com.apple.TextEdit", doc)
        if stable("editor") != started:
            raise RuntimeError("lost Keyrill EN or its server on first activation of TextEdit")
        if desktop.exists():
            trace = stages.open()

            def check(host, mode, case, after=None):
                print("generated", host, case, flush=True)
                expected = (mode, started[1])
                if stable(host, mode) != expected:
                    raise RuntimeError("unexpected input server")
                key_down.clear()
                print(trace.read(), end="", flush=True)
                try:
                    subprocess.run([desktop, sys.argv[1], host, case], check=True, timeout=12)
                finally:
                    print(trace.read(), end="", flush=True)
                    if host == "browser":
                        print("Safari DOM", document, "blur", lost_focus.is_set(),
                              "keydown", key_down.is_set(), flush=True)
                if stable(host, after or mode) != (after or mode, started[1]):
                    raise RuntimeError("server or mode changed")
                print("passed", host, case, flush=True)

            if automatic:
                output("open", "-b", "com.apple.Safari")
                stable("browser", "EN")
                lost_focus.clear()
                for case, before, after, state in (
                    ("correction", "EN", "RU", "separator"),
                    ("ru-first", "RU", "RU", "ru-first"),
                    ("ru-letters", "RU", "RU", "ru-letters"),
                    ("ru", "RU", "EN", "ru"),
                    ("en-first", "EN", "EN", "en-next"),
                ):
                    check("browser", before, case, after)
                    if lost_focus.is_set() or document != state:
                        raise RuntimeError("Safari focus or DOM mismatch")
                return 0

            for host in ("editor", "browser"):
                if host == "browser":
                    output("open", "-b", "com.apple.Safari")
                for case in ("correction", "reversal", "partial", "erase", "burst", "late-reversal"):
                    check(host, "EN", case)
                check(host, "EN", "separator")
            # Use the same in-place transition in both clients.
            russian = ("refocus", "ru-first", "ru-letters", "ru", "ru-reversal")
            output("open", "-b", "com.apple.TextEdit", doc)
            check("editor", "EN", "finish")
            output(probe, "menu-RU")
            for case in russian:
                check("editor", "RU", case)
            output(probe, "menu-EN")
            check("editor", "EN", "restored")
            output("open", "-b", "com.apple.Safari")
            check("browser", "EN", "refocus")
            if document != "separator":
                raise RuntimeError("unexpected initial Safari document")
            lost_focus.clear()
            check("browser", "EN", "finish")
            output(probe, "menu-RU")
            for case in russian:
                check("browser", "RU", case)
                expected = "separator" if case == "refocus" else case
                if lost_focus.is_set() or document != expected:
                    raise RuntimeError("Safari focus or DOM mismatch")
            output("open", "-b", "com.apple.TextEdit", doc)
            check("editor", "RU", "restored")
            output("open", "-b", "com.apple.Safari")
            check("browser", "RU", "restored")
            return 0
        failures = 0
        for field in ("browser", "address"):
            for mode, expected in (("RU", "RU"), ("EN", "EN"), ("RU", "EN"), ("EN", "RU")):
                output(probe, mode)
                initial = stable("editor", mode)
                output("open", "-b", "com.apple.Safari")
                if field == "address":
                    # Safari may restore focus to either the page or the address bar.
                    deadline = time.monotonic() + 12
                    while output(probe, "status").split()[0] not in ("browser", "address"):
                        if time.monotonic() >= deadline:
                            raise RuntimeError("Safari did not become active")
                        time.sleep(0.1)
                    output(probe, "address")
                away = stable(field)
                selected = away
                if expected != mode:
                    output(probe, expected)
                    selected = stable(field, expected)
                output("open", "-b", "com.apple.TextEdit", doc)
                back = stable("editor")
                passed = initial == away == (mode, started[1]) and selected == back == (
                    expected,
                    started[1],
                )
                failures += not passed
                result = "passed" if passed else "failed"
                print(field, mode, expected, initial, away, selected, back, result, flush=True)
        return int(failures != 0)


if __name__ == "__main__":
    sys.exit(main())
