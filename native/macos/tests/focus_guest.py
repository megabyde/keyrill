"""Guest half of the TextEdit and Safari source persistence test."""

import hashlib
import json
import os
import re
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
document = "unknown"
automatic = (root / "automatic").exists()
history_states = {}


def read_history():
    rows = (root / "history.tsv").read_text(encoding="utf-8").splitlines()
    seed, count = map(int, rows[0].split("\t"))
    if not (0 <= seed <= 65535 and 26 <= count <= 30 and len(rows) == count + 1):
        raise RuntimeError("incomplete history")
    print(f"history_seed={seed} steps={count}", flush=True)
    steps = []
    field = 0
    for i, row in enumerate(rows[1:]):
        target, keys, a, b = row.split("\t")
        if keys == "@":
            field ^= 1
        elif not re.fullmatch(r"[cgbjrxheloKZE_<>-]{1,12}", keys):
            raise RuntimeError("invalid history keys")
        if target != str(field) or not all(
            re.fullmatch(r":[a-zа-я ]{0,128}", doc) for doc in (a, b)
        ):
            raise RuntimeError("invalid history state")
        # A reversal can return to a previous DOM state. Give it the same public ID.
        state = history_states.setdefault(b[1:], f"history-{i}") if b[1:] else "split-next"
        steps.append((field, keys == "@", state))
    return seed, steps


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
const prefix = 'FIXTURE_PREFIX';
const commands = prefix + 'цщкдв цщкдв ';
const kept = commands + 'ghbdtn ';
const escaped = kept + 'ghbdtn ';
const cases = new Map([
    [prefix, 'separator'],
    [prefix + 'ц', 'ru-first'],
    [prefix + 'w', 'en-first'],
    [prefix + 'цщкдв', 'ru-letters'],
    [prefix + 'world ', 'ru'],
    [prefix + 'world w', 'en-next'],
    [prefix + 'цщкдв ', 'ru-reversal'],
    [prefix + 'цщкдв ц', 'resume-ru-first'],
    [prefix + 'цщкдв цщкдв', 'resume-ru-letters'],
    [prefix + 'цщкдв world ', 'resume-ru'],
    [commands, 'resume-ru-reversal'],
    [commands + 'ghbdtn', 'typed'],
    [commands + 'привет', 'converted'],
    [kept, 'kept'],
    [kept + 'ghbdtt', 'typo'],
    [kept + 'ghbdt', 'shortened'],
    [kept + 'ghbdtn', 'repaired'],
    [kept + 'привет ', 'corrected'],
    [escaped, 'escaped'],
    [escaped + 'ghb', 'split-start'],
    [escaped + 'ghbdtn', 'split-word'],
    [escaped + 'ghbdtn ', 'split-literal'],
    [escaped + 'ghbdtn привет ', 'split-next'],
]);
for (const [suffix, id] of HISTORY_STATES) {
    cases.set(escaped + 'ghbdtn привет ' + suffix, id);
}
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
field.addEventListener('input', observe);
document.addEventListener('selectionchange', observe);
field.focus();
signal();
</script>"""
            prefix = "привет " if automatic else "ghbdtn привет x "
            body = body.replace("FIXTURE_PREFIX", prefix).replace(
                "HISTORY_STATES", json.dumps(list(history_states.items()))
            ).encode()
        elif self.path == "/focus":
            focused.set()
        elif self.path == "/blur":
            focused.clear()
            lost_focus.set()
        elif self.path in {
            "/state/separator", "/state/ru-letters", "/state/ru", "/state/ru-reversal",
            "/state/ru-first", "/state/en-first", "/state/en-next",
            "/state/resume-ru-first", "/state/resume-ru-letters",
            "/state/resume-ru", "/state/resume-ru-reversal",
            "/state/typed", "/state/converted", "/state/kept", "/state/typo",
            "/state/shortened", "/state/repaired", "/state/corrected", "/state/escaped",
            "/state/split-start", "/state/split-word", "/state/split-literal", "/state/split-next",
            "/state/selection", "/state/other",
        } or self.path in {"/state/" + value for value in history_states.values()}:
            document = self.path.split("/")[-1]
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


def stable(host, expected=None, *, timeout=12, dom=None):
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
        if dom is not None and lost_focus.is_set():
            raise RuntimeError("Safari lost focus")
        if (
            front == host
            and (dom is None or document == dom)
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
        f"setup failed: expected {host} {expected}, last {previous}, page focused={focused.is_set()}, "
        f"expected DOM {dom}, last {document}"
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
    history = read_history() if "KEYRILL_HISTORY" in os.environ else None
    if history and (automatic or not (root / "desktop").exists()):
        raise RuntimeError("history requires the manual desktop job")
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
            def check(host, mode, case, after=None, *, dom=None):
                print("generated", host, case, flush=True)
                if stable(host, mode) != (mode, started[1]):
                    raise RuntimeError("unexpected input server")
                try:
                    subprocess.run([desktop, sys.argv[1], host, case], check=True, timeout=12)
                finally:
                    if host == "browser":
                        print("Safari DOM", document, "blur", lost_focus.is_set(), flush=True)
                final_mode = after or mode
                if stable(host, final_mode, dom=dom) != (final_mode, started[1]):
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
                    check("browser", before, case, after, dom=state)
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
            stable("browser", "EN")
            lost_focus.clear()
            check("browser", "EN", "refocus", dom="separator")
            check("browser", "EN", "finish", dom="separator")
            output(probe, "menu-RU")
            for case in russian:
                check("browser", "RU", case, dom="separator" if case == "refocus" else case)

            # Leave RU selected. Check new input in each reactivated client, not just
            # the text that was already there before the application switch.
            for host in ("editor", "browser"):
                if host == "editor":
                    output("open", "-b", "com.apple.TextEdit", doc)
                else:
                    output("open", "-b", "com.apple.Safari")
                    stable("browser", "RU")
                    lost_focus.clear()
                check(host, "RU", "restored", dom="ru-reversal" if host == "browser" else None)
                for step in russian[1:]:
                    case = "resume-" + step
                    check(host, "RU", case, dom=case if host == "browser" else None)
            # Space sees the same letters after explicit reversal and after a typo repair.
            output(probe, "menu-EN")
            for host in ("browser", "editor"):
                if host == "editor":
                    output("open", "-b", "com.apple.TextEdit", doc)
                for case in (
                    "typed", "converted", "undo-manual", "kept", "typo", "shortened",
                    "repaired", "corrected", "escaped", "late-after-escape",
                ):
                    state = {"undo-manual": "typed", "late-after-escape": "escaped"}.get(case, case)
                    check(host, "EN", case, dom=state if host == "browser" else None)

            # Finish the interrupted word in Safari after correcting a word in TextEdit.
            output("open", "-b", "com.apple.Safari")
            stable("browser", "EN")
            lost_focus.clear()
            check("browser", "EN", "split-start", dom="split-start")
            output("open", "-b", "com.apple.TextEdit", doc)
            check("editor", "EN", "split-other")
            output("open", "-b", "com.apple.Safari")
            stable("browser", "EN")
            lost_focus.clear()
            check("browser", "EN", "split-returned", dom="split-start")
            check("browser", "EN", "split-word", dom="split-word")
            check("browser", "EN", "split-literal", dom="split-literal")
            check("browser", "EN", "split-next", dom="split-next")
            output("open", "-b", "com.apple.TextEdit", doc)
            check("editor", "EN", "split-other-restored")
            if history:
                seed, steps = history
                for i, (field, switch, state) in enumerate(steps):
                    host = "browser" if field else "editor"
                    if switch:
                        if field:
                            output("open", "-b", "com.apple.Safari")
                            stable("browser", "EN")
                            lost_focus.clear()
                        else:
                            output("open", "-b", "com.apple.TextEdit", doc)
                    check(host, "EN", f"history-{i}", dom=state if field else None)
                print(f"Passed history_seed={seed} steps={len(steps)}", flush=True)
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
