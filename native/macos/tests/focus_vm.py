"""Exercise the packaged input method in a fresh macOS guest. Never use a personal VM."""

import hashlib
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
IMAGE = "ghcr.io/cirruslabs/macos-golden-gate-base@sha256:75b5f048b350c584f2cdfde31671debc952463cfeb3258211a773539369afae1"
GUEST = "/Volumes/My Shared Files/fixture"


def run_guest(vm, share):
    # Keep the guest off the LAN. The agent uses virtio sockets and the page uses loopback.
    link, peer = socket.socketpair(socket.AF_UNIX, socket.SOCK_DGRAM)
    with link, peer:
        launch = [
            "tart",
            "run",
            "--no-graphics",
            "--no-audio",
            "--no-clipboard",
            "--no-usb-accessories",
            "--net-fd",
            str(link.fileno()),
            "--dir",
            f"fixture:{share}:ro",
            vm,
        ]
        process = subprocess.Popen(launch, pass_fds=(link.fileno(),))
        try:
            deadline = time.monotonic() + 180
            while process.poll() is None and time.monotonic() < deadline:
                try:
                    login = subprocess.run(
                        ["tart", "exec", vm, "/bin/launchctl", "managername"],
                        check=False,
                        capture_output=True,
                        text=True,
                        timeout=8,
                    )
                    if login.returncode == 0 and login.stdout.strip() == "Aqua":
                        break
                except subprocess.TimeoutExpired:
                    pass
                time.sleep(2)
            else:
                sys.exit("Guest did not reach an Aqua login")
            return subprocess.run(
                ["tart", "exec", vm, "/usr/bin/python3", f"{GUEST}/focus_guest.py", vm],
                check=False,
                timeout=240,
            ).returncode
        finally:
            if process.poll() is None:
                subprocess.run(["tart", "stop", vm], check=True, timeout=90)
            process.wait(timeout=45)


def main():
    desktop = sys.argv[1:2] == ["--desktop"]
    if desktop:
        del sys.argv[1]
    if len(sys.argv) > 2 or not shutil.which("tart"):
        sys.exit("Usage: ./tools/verify macos-focus or macos-desktop [trusted-app.zip] (requires Tart)")
    vm = "keyrill-focus-" + uuid.uuid4().hex
    os.environ["TART_NO_AUTO_PRUNE"] = "1"
    Path("target").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as directory:
        share = Path(directory).resolve()
        # Share just the test and its app, never the checkout, home directory or Tart cache.
        archive = share / "KeyrillAlpha.zip"
        if len(sys.argv) == 2:
            shutil.copyfile(sys.argv[1], archive)
        else:
            with tempfile.TemporaryDirectory(dir="target", suffix=".noindex") as build:
                out = Path(build).resolve().relative_to(Path.cwd())
                subprocess.run(
                    ["make", "bundle", f"BUNDLE_DIR={out}", "SIGN_IDENTITY=-"], check=True
                )
                subprocess.run(
                    [
                        "ditto",
                        "-c",
                        "-k",
                        "--keepParent",
                        "--noextattr",
                        "--norsrc",
                        out / "KeyrillAlpha.app",
                        archive,
                    ],
                    check=True,
                )
        (share / "guest-id").write_text(vm)
        print("archive", hashlib.sha256(archive.read_bytes()).hexdigest(), flush=True)
        shutil.copyfile(HERE / "focus_guest.py", share / "focus_guest.py")
        subprocess.run(
            ["native/macos/build.sh", "focus-guest"],
            env={**os.environ, "KEYRILL_NATIVE_OUT": str(share)},
            check=True,
        )
        if desktop:
            seed = int(os.environ.get("KEYRILL_TIMING_SEED", "0"))
            if not 0 <= seed <= 65535:
                sys.exit("Expected KEYRILL_TIMING_SEED in 0..65535")
            print("timing seed", seed, flush=True)
            (share / "timing").write_text(str(seed))
            subprocess.run(
                ["xcrun", "swiftc", "tools/desktop/mac.swift", "-o", share / "desktop"],
                check=True,
            )
        subprocess.run(["tart", "clone", IMAGE, vm], check=True)
        try:
            subprocess.run(["tart", "set", vm, "--cpu", "4", "--memory", "8192"], check=True)
            return run_guest(vm, share)
        finally:
            subprocess.run(["tart", "delete", vm], check=True)


if __name__ == "__main__":
    sys.exit(main())
