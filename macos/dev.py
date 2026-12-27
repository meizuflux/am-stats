"""Watch app inputs and relaunch only our SwiftPM debug process."""
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent


def inputs():
    paths = [ROOT / "Package.swift", *sorted((ROOT / "Sources").rglob("*"))]
    result = {}
    for path in paths:
        if path.name.startswith(".") or not path.is_file():
            continue
        try:
            stat = path.stat()
        except FileNotFoundError:  # editor replaced the file during a scan
            continue
        result[path] = (stat.st_mtime_ns, stat.st_size, stat.st_ino)
    return result


def is_frontmost(pid):
    try:
        front = subprocess.check_output(["lsappinfo", "front"], text=True).strip()
        asn = front.splitlines()[0].strip()
        info = subprocess.check_output(["lsappinfo", "info", "-only", "pid", asn], text=True)
    except (OSError, subprocess.CalledProcessError, IndexError):
        return False
    match = re.search(r"pid = (\d+)", info)
    return bool(match) and int(match.group(1)) == pid


def stop(app):
    if app is not None and app.poll() is None:
        app.terminate()
        try:
            app.wait(timeout=3)
        except subprocess.TimeoutExpired:
            app.kill()
            app.wait()


def watch(arguments):
    developer = Path("/Applications/Xcode.app/Contents/Developer")
    if developer.is_dir():
        os.environ.setdefault("DEVELOPER_DIR", str(developer))
    app = previous = None
    launched = False
    try:
        while True:
            current = inputs()
            if current == previous:
                time.sleep(0.35)
                continue
            time.sleep(0.2)
            if current != inputs():
                continue
            previous = current
            print("Building debug…", flush=True)
            result = subprocess.run(
                ["swift", "build", "-c", "debug", "--disable-index-store"],
                cwd=ROOT,
            )
            if result.returncode:
                print("Build failed. Waiting for edits.", flush=True)
                continue
            if current != inputs():
                continue
            foreground = not launched or (app is not None and is_frontmost(app.pid))
            stop(app)
            env = dict(os.environ)
            if not foreground:
                env["AMSTATS_BACKGROUND_LAUNCH"] = "1"
            app = subprocess.Popen([ROOT / ".build/debug/ListeningHistory", *arguments],
                                   cwd=ROOT, env=env, start_new_session=True)
            launched = True
            print(f"Running debug PID {app.pid}. Watching Sources and Package.swift. Ctrl-C stops.", flush=True)
    finally:
        stop(app)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    arguments = []
    if len(sys.argv) > 1 and sys.argv[1]:
        snapshot = Path(sys.argv[1]).resolve()
        if not snapshot.is_file():
            sys.exit(f"Missing snapshot: {snapshot}")
        arguments.append(snapshot)
    else:
        local = ROOT.parent / "analysis/local"
        if not (local / "current.json").exists() and not (local / "listening.duckdb").exists() and (ROOT.parent / "temp").is_dir():
            env = dict(os.environ)
            env["PYTHONPATH"] = str(ROOT.parent / "analysis")
            subprocess.run([
                sys.executable, "-m", "amstats.import_pipeline",
                "--input", "temp", "--output-dir", str(local), "--profile", "core",
            ], cwd=ROOT.parent, env=env, check=True)
    try:
        watch(arguments)
    except KeyboardInterrupt:
        pass
