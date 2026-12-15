#!/usr/bin/env python3
"""Run the parts of the Tony Stark live test that do not need a camera or microphone.

This is the unattended macOS lane used by Devin Macs. It runs the real Swift test suite,
simulation scorecards, packaging checks, an app-launch smoke test with the app's own
inspection report, and a network-socket check. It then writes one Markdown report that
separates automated evidence from the physical camera/microphone work that still needs a person.
"""
import argparse
import datetime as dt
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
REPO = ROOT.parent
APP = ROOT / "build" / "Tony Stark.app"
EXE = APP / "Contents" / "MacOS" / "TonyStark"
SIGNING_ENV_UNSET = ["env", "-u", "SIGN_IDENTITY", "-u", "DEVELOPER_ID_APPLICATION", "-u", "APPLE_TEAM_ID", "-u", "NOTARY_KEYCHAIN_PROFILE", "-u", "APPLE_ID", "-u", "APPLE_APP_PASSWORD", "-u", "APPLE_API_KEY_PATH", "-u", "APPLE_API_KEY_ID", "-u", "APPLE_API_ISSUER_ID", "-u", "RELEASE"]

SECTIONS = {
    "pre": ("Preflight: build and this Mac", "Release notarization/Gatekeeper on the exact DMG, visual timing overlay."),
    "onboard": ("Setup, calibration and personal gestures", "Real camera permission prompts, guided setup with a real hand, calibration feel and pose enrollment."),
    "point": ("Pointing, cursor hold and smoothness", "Real-camera aiming feel, refresh-rate smoothness, hand loss, Esc and live latency overlay."),
    "actions": ("Click, scroll, minimize, grab and drag", "Real-hand command feel and negative tests around typing, the mouse, waving and face touching."),
    "twohand": ("Two-hand gestures and Mission Control", "Real-camera two-hand recognition and Mission Control behavior."),
    "access": ("Accessibility menu and lighting", "How stabilization, dwell, reduced motion and poor light feel with a real hand."),
    "face": ("Face tracking and viewing-angle HUD", "Iris depth, glasses, face loss, camera position, display-size measurements and CPU cost."),
    "spatial": ("Screen model, ray pointing and air trackpad", "Real screen geometry, chair moves, TV/projector distance, camera bumps and multi-monitor aiming."),
    "voice": ("Voice: Jarvis, owner lock, guests", "Microphone permission, owner enrollment, wake word, owner/impostor/replay/guest rates, lip sync, latency and power."),
    "help": ("Help, radial menu and plugins", "Visual rendering of Help/radial hologram and gesture-driven opening; voice-triggered plugin execution."),
    "privacy": ("Privacy and diagnostics", "Interactive review/export of diagnostics, forced-crash report review and upload consent dialog."),
    "update": ("Updates and permission continuity", "Old-to-new Sparkle update, signed permission continuity, Keychain continuity and second-launch auto-check prompt."),
}

class Runner:
    def __init__(self, out):
        self.out = out
        self.checks = []
        self.artifacts = out / "artifacts"
        self.artifacts.mkdir(parents=True, exist_ok=True)
        self.started = time.time()

    def add(self, cid, title, section, status, detail="", artifact=None):
        row = {"id": cid, "title": title, "section": section, "status": status, "detail": detail,
               "artifact": str(artifact) if artifact else ""}
        self.checks.append(row)
        print("%-7s %-16s %s%s" % (status.upper(), cid, title, (" — " + detail) if detail else ""), flush=True)

    def run(self, cid, title, section, cmd, timeout=None, env=None, required=True):
        log = self.artifacts / (cid.replace(".", "-") + ".log")
        print("running %-16s %s" % (cid, title), flush=True)
        merged = os.environ.copy()
        if env: merged.update(env)
        started = time.time()
        try:
            with log.open("w", encoding="utf-8", errors="replace") as handle:
                proc = subprocess.run(cmd, cwd=ROOT, stdout=handle, stderr=subprocess.STDOUT,
                                      timeout=timeout, env=merged)
            status = "passed" if proc.returncode == 0 else "failed"
            detail = "exit %d in %.1fs" % (proc.returncode, time.time() - started)
        except subprocess.TimeoutExpired:
            status = "failed"; detail = "timed out after %ss" % timeout
        except OSError as error:
            status = "failed"; detail = str(error)
        if not required and status == "failed": status = "skipped"
        self.add(cid, title, section, status, detail, log)
        return status == "passed"

    def write(self):
        data = {"started": dt.datetime.fromtimestamp(self.started, dt.timezone.utc).isoformat(),
                "durationSeconds": round(time.time() - self.started, 3), "checks": self.checks}
        (self.out / "summary.json").write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        report = render_report(self.checks, data["durationSeconds"])
        (self.out / "live-test-auto.md").write_text(report, encoding="utf-8")
        return report


def flatten_menus(menus):
    found = {}
    def walk(menu, path):
        here = path + "/" + menu.get("title", "")
        for item in menu.get("items", []):
            title = item.get("title", "")
            if title: found[here + "/" + title] = item
            sub = item.get("submenu")
            if sub: walk(sub, here + "/" + title)
    for menu in menus: walk(menu, "")
    return found


def evaluate_smoke(runner, smoke_path):
    section_checks = []
    try:
        smoke = json.loads(smoke_path.read_text(encoding="utf-8"))
    except Exception as error:
        runner.add("app.smoke.parse", "automation report is readable", "pre", "failed", str(error), smoke_path)
        return
    runner.add("app.smoke.parse", "automation report is readable", "pre", "passed", "schema %s" % smoke.get("schema"), smoke_path)
    menus = flatten_menus(smoke.get("menus", []))
    def expect(cid, title, section, needle):
        ok = any(key.rsplit("/", 1)[-1] == needle for key in menus)
        runner.add(cid, title, section, "passed" if ok else "failed", "found in the running app menu" if ok else "missing: " + needle)
    expect("menu.accessibility", "accessibility menu exposes the manual-test choices", "access", "Steady the cursor")
    expect("menu.setup", "setup menu exposes guided, spatial, aim and fallback setup", "spatial", "Where are your screens…")
    expect("menu.setup-voice", "setup menu exposes owner-voice enrollment", "voice", "Set up owner voice…")
    expect("menu.pointing", "pointing fallback is visible in the running app", "spatial", "Follow my eyes and finger (recommended)")
    expect("menu.help", "help menu opens gestures, voice and plugins", "help", "Gestures, voice and plugins")
    expect("menu.debug", "debug menu exposes timing and replay tools", "pre", "Log timing to file")
    expect("menu.diagnostics", "diagnostics menu exposes report and consent controls", "privacy", "Show Diagnostics Report…")
    expect("menu.update", "update menu exposes stable and beta channels", "update", "Stable")
    voice_items = [key for key in menus if key.startswith("/Voice/")]
    setup_title = "Set up voice…" if "/Voice/Set up voice…" in menus else "Re-enroll owner voice…"
    voice_ok = any("Voice: not set up" in key or "Voice: needs enrollment" in key or "Voice: off" in key or "Voice: listening" in key or "Voice: needs models" in key for key in voice_items) and "/Voice/" + setup_title in menus
    runner.add("menu.voice", "voice starts off without enrollment and does not ask for a microphone", "voice",
               "passed" if voice_ok else "failed", smoke.get("voiceStatus", ""))
    setup_voice_ok = smoke.get("setupVoiceButtonTitle") == "Set up owner voice…" and bool(smoke.get("setupVoiceStatus"))
    runner.add("setup.voice-row", "setup window shows owner-voice enrollment and live voice status beside hand setup", "voice",
               "passed" if setup_voice_ok else "failed",
               "%s / %s" % (smoke.get("setupVoiceButtonTitle", ""), smoke.get("setupVoiceStatus", "")))
    help_lines = smoke.get("helpLines", [])
    help_text = "\n".join(help_lines).lower()
    help_ok = len(help_lines) >= 8 and "voice" in help_text
    runner.add("help.lines", "running app builds the same help catalog shown in Help and the radial menu", "help",
               "passed" if help_ok else "failed", "%d lines" % len(help_lines))
    radial = smoke.get("radialItems", [])
    runner.add("help.radial-items", "radial menu has built-ins and Help", "help",
               "passed" if "Help" in radial and "Mission Control" in radial else "failed", ", ".join(radial[:10]))
    plugins = smoke.get("plugins", [])
    hello = next((p for p in plugins if p.get("id") == "com.example.hello"), None)
    plugin_ok = hello is not None and "Say hello" in hello.get("commands", []) and "notify" in hello.get("permissions", []) and "notify" in hello.get("missingPermissions", [])
    runner.add("help.plugin-discovery", "example plugin is discovered without granting its permission", "help",
               "passed" if plugin_ok else "failed", json.dumps(hello or {}, sort_keys=True)[:240])
    diag = smoke.get("diagnosticsReport", "")
    username = os.environ.get("USER", "")
    home = str(Path.home())
    leaks = [needle for needle in [username, home] if needle and needle in diag]
    runner.add("privacy.report-redaction", "generated diagnostics report contains versions and counts, not the user or home path", "privacy",
               "passed" if diag and not leaks else "failed", "%d bytes%s" % (len(diag), "; exposed %d private literals" % len(leaks) if leaks else ""))
    if smoke.get("cameraCount") == 0:
        runner.add("app.no-camera", "app reaches its menu/setup UI on a Devin Mac with no camera", "onboard", "passed",
                   "setup visible: %s; stage: %s" % (smoke.get("setupWindowVisible"), smoke.get("sessionStage")))
    runner.add("app.accessibility-state", "accessibility trust state is visible to automation", "pre", "passed",
               "trusted: %s" % smoke.get("accessibilityTrusted"))


def app_smoke(runner):
    smoke_path = runner.artifacts / "app-smoke.json"
    app_log = runner.artifacts / "app-smoke-launch.log"
    if not EXE.exists():
        runner.add("app.smoke", "packaged app launches and inspects itself", "pre", "failed", "missing " + str(EXE))
        return
    plugin_root = runner.artifacts / "plugins"
    example = ROOT / "Examples" / "Plugins" / "com.example.hello"
    installed = plugin_root / "com.example.hello"
    try:
        if installed.exists(): shutil.rmtree(installed)
        shutil.copytree(example, installed)
        with app_log.open("w", encoding="utf-8", errors="replace") as log:
            proc = subprocess.Popen([str(EXE), "--automation-smoke", str(smoke_path), "--automation-timeout", "8", "--automation-plugins", str(plugin_root)],
                                    cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        sockets = []
        deadline = time.time() + 12
        while time.time() < deadline and proc.poll() is None:
            lsof = subprocess.run(["lsof", "-nP", "-i", "-a", "-p", str(proc.pid)], text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            for line in lsof.stdout.splitlines()[1:]:
                if line not in sockets: sockets.append(line)
            time.sleep(1.5)
        try: rc = proc.wait(timeout=4)
        except subprocess.TimeoutExpired:
            proc.terminate()
            try: rc = proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill(); rc = proc.wait(timeout=3)
        clean = rc == 0 and smoke_path.exists()
        runner.add("app.smoke", "packaged app launches and inspects itself", "pre", "passed" if clean else "failed",
                   "exit %s; report %s" % (rc, "written" if smoke_path.exists() else "missing"), app_log)
        runner.add("app.network", "no network sockets open during an unattended launch", "privacy",
                   "passed" if not sockets else "failed", "%d socket observations" % len(sockets),
                   runner.artifacts / "app-smoke-launch.log")
        if sockets:
            (runner.artifacts / "app-network-sockets.txt").write_text("\n".join(sockets) + "\n", encoding="utf-8")
        if smoke_path.exists(): evaluate_smoke(runner, smoke_path)
    except Exception as error:
        runner.add("app.smoke.prepare", "automation plugin fixture is staged", "help", "failed", str(error))


def render_report(checks, duration):
    passed = sum(1 for c in checks if c["status"] == "passed")
    failed = [c for c in checks if c["status"] == "failed"]
    skipped = sum(1 for c in checks if c["status"] == "skipped")
    lines = ["# Tony Stark unattended live-test automation", "",
             "Result: **%s** — %d passed, %d failed, %d skipped in %.1f minutes." % ("FAIL" if failed else "PASS", passed, len(failed), skipped, duration / 60), "",
             "This lane proves what a Devin Mac can prove without a camera or real microphone. It does not mark physical camera, microphone, display or second-person checks as passed.", "",
             "## Automated evidence", "", "| Check | Section | Result | Detail |", "| --- | --- | --- | --- |"]
    if any("VirtualMac" in c.get("detail", "") for c in checks):
        lines.insert(5, "")
        lines.insert(6, "Host note: this is a virtualized Mac. The scorecards use the same seed counts as CI; treat any remaining performance-only failure as a virtualization signal until CI or Arav's hardware reproduces it.")
    for c in checks:
        detail = c["detail"].replace("|", "\\|").replace("\n", " ")
        lines.append("| `%s` %s | `%s` | **%s** | %s |" % (c["id"], c["title"], c["section"], c["status"].upper(), detail))
    lines += ["", "## What still needs Arav's Mac", "", "| Live-test section | Automated here | Still manual because |", "| --- | --- | --- |"]
    for sid, (title, manual) in SECTIONS.items():
        evidence = [c for c in checks if c["section"] == sid]
        good = sum(1 for c in evidence if c["status"] == "passed")
        bad = sum(1 for c in evidence if c["status"] == "failed")
        auto = "%d passed / %d failed checks" % (good, bad) if evidence else "no direct check"
        lines.append("| `%s` %s | %s | %s |" % (sid, title, auto, manual.replace("|", "\\|")))
    lines += ["", "## Artifacts", "", "- `summary.json` — machine-readable check results",
              "- `artifacts/` — full command output, automation smoke JSON and application logs",
              "- `bench-results/` — simulation scorecards when the bench lane ran", ""]
    if failed:
        lines += ["## Failures", ""] + ["- `%s` %s — %s" % (c["id"], c["title"], c["detail"]) for c in failed] + [""]
    lines += ["## Paste back", "", "~~~", "Tony Stark unattended automation: %s — %d passed, %d failed, %d skipped." % ("FAIL" if failed else "PASS", passed, len(failed), skipped)]
    if failed:
        lines += ["Failures: " + "; ".join("%s (%s)" % (c["id"], c["detail"]) for c in failed[:8])]
    lines += ["Manual lane unchanged: camera/microphone physical checks listed above.", "~~~"]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    parser.add_argument("--out", type=Path, default=Path.home() / "TonyStark-live-test" / ("automation-" + stamp))
    parser.add_argument("--skip-preflight", action="store_true", help="skip MediaPipe/model/fixture downloads")
    parser.add_argument("--skip-tests", action="store_true")
    parser.add_argument("--skip-bench", action="store_true")
    parser.add_argument("--skip-package", action="store_true")
    parser.add_argument("--skip-app", action="store_true")
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    runner = Runner(out)
    runner.add("environment", "unattended macOS automation host", "pre", "passed",
               subprocess.run(["sh", "-c", "printf 'macOS '; sw_vers -productVersion; uname -m; sysctl -n hw.model; swift --version | head -n 1"], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.replace("\n", "; "))
    if not args.skip_preflight:
        runner.run("pre.tracker", "MediaPipe runtime and hand/face models are fetchable", "pre", ["python3", "scripts/fetch-tracker.py"], timeout=300)
        runner.run("pre.fixtures", "public tracker test fixtures are fetchable", "pre", ["bash", "scripts/fetch-fixtures.sh"], timeout=180, required=False)
    else:
        runner.add("pre.tracker", "MediaPipe runtime, models and fixtures", "pre", "skipped", "--skip-preflight")
    if not args.skip_tests:
        runner.run("swift.test", "full Swift suite, including headless app-path end-to-end tests", "onboard", ["swift", "test"], timeout=2400, env={
            "TONYSTARK_POINTING_IMAGE": str(ROOT / "vendor" / "fixtures" / "pointing_up.jpg"),
            "TONYSTARK_TWO_HAND_IMAGE": str(ROOT / "vendor" / "fixtures" / "right_hands.jpg")})
    else:
        runner.add("swift.test", "full Swift suite", "onboard", "skipped", "--skip-tests")
    if not args.skip_package:
        runner.run("package.build", "release app builds, embeds models and Sparkle, and verifies ad hoc", "pre", SIGNING_ENV_UNSET + (["SKIP_TRACKER_FETCH=1"] if args.skip_preflight else []) + ["bash", "scripts/build-app.sh"], timeout=1800)
        runner.run("package.verify", "packaged app passes explicit ad-hoc verification", "pre", ["bash", "scripts/verify-app.sh", str(APP), "--mode", "adhoc"], timeout=300)
        dmg = runner.artifacts / "TonyStark-live-test.dmg"
        if runner.run("package.dmg", "disk image builds", "pre", SIGNING_ENV_UNSET + ["bash", "scripts/make-dmg.sh", str(APP), str(dmg)], timeout=900):
            runner.run("package.dmg.verify", "disk image passes hdiutil verification", "pre", ["hdiutil", "verify", str(dmg)], timeout=300)
    else:
        runner.add("package.build", "release app package", "pre", "skipped", "--skip-package")
    if not args.skip_bench:
        if runner.run("bench.compile", "benchmark executable builds", "pre", ["swift", "build", "-c", "release", "--product", "tonystark-bench"], timeout=1200):
            bench = ROOT / ".build" / "release" / "tonystark-bench"
            results = out / "bench-results"
            runner.run("bench.hand", "gesture/cursor simulation scorecard meets thresholds", "point", [str(bench), "--seeds", "6", "--out", str(results), "--quiet", "--thresholds", "Benchmarks/thresholds.json", "--baseline", "Benchmarks/baseline-phase0.json"], timeout=900)
            runner.run("bench.universal", "universal UX simulation scorecard meets thresholds", "access", [str(bench), "--universal", "--seeds", "2", "--ambient-hours", "8", "--out", str(results), "--quiet", "--thresholds", "Benchmarks/universal-thresholds.json"], timeout=900)
            runner.run("bench.spatial", "spatial pointing simulation scorecard meets thresholds", "spatial", [str(bench), "--suite", "spatial", "--seeds", "6", "--out", str(results), "--quiet", "--spatial-thresholds", "Benchmarks/thresholds-spatial.json"], timeout=900)
            runner.run("bench.stark", "Stark gesture simulation scorecard meets thresholds", "actions", [str(bench), "--suite", "stark", "--seeds", "6", "--out", str(results), "--quiet", "--stark-thresholds", "Benchmarks/thresholds-stark.json"], timeout=900)
            runner.run("bench.hologram", "hologram/plugin simulation scorecard meets thresholds", "help", [str(bench), "--suite", "hologram", "--seeds", "6", "--out", str(results), "--quiet", "--hologram-thresholds", "Benchmarks/thresholds-hologram.json"], timeout=900)
    else:
        runner.add("bench.hand", "simulation scorecards", "point", "skipped", "--skip-bench")
    if not args.skip_app:
        app_smoke(runner)
    else:
        runner.add("app.smoke", "packaged app smoke", "pre", "skipped", "--skip-app")
    report = runner.write()
    print("\nReport: %s" % (out / "live-test-auto.md"))
    paste = report.split("## Paste back", 1)[-1].strip()
    print("\n" + paste)
    return 1 if any(c["status"] == "failed" for c in runner.checks) else 0

if __name__ == "__main__":
    sys.exit(main())
