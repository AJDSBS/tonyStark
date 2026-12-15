import base64
import contextlib
import io
import json
import os
import signal
import select
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
import wave
import zipfile
from pathlib import Path

SCRIPTS = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
sys.path.insert(0, SCRIPTS)

import importlib.util


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(SCRIPTS, filename))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


appcast = load("appcast_tool", "appcast-tool.py")
plist = load("plist_tool", "plist-tool.py")
session = load("live_test_session", "live-test-session.py")
liveauto = load("live_test_auto", "live-test-auto.py")
capture = load("voice_capture_ingest", "voice-capture/ingest-voice-capture.py")


class VoiceCaptureTests(unittest.TestCase):
    def fixture(self, tmp, extra=None, speech_bounds=None, owner_sessions=(1, 2)):
        enrollment, commands = capture.protocol()
        voice = io.BytesIO()
        with wave.open(voice, "wb") as audio:
            audio.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            audio.writeframes(b"\x01\0" * 16000)
        takes = []

        def take(key, prompt, role, session, speaker, command=None, flags=()):
            start, end = (speech_bounds or {}).get(key, (0.2, 0.8))
            takes.append(dict(item=dict(id=key, prompt=prompt, role=role, session=session, speaker=speaker,
                                        condition="quiet", command=command), file=f"audio/{key}.wav",
                              timestamp="2026-01-01T00:00:00Z", mic="fixture", duration=1, rmsDBFS=-20,
                              snrDB=20, speechStart=start, speechEnd=end, flags=flags))

        for i, text in enumerate(enrollment, 1):
            take(f"s1-owner-enroll-{i}", text, "enroll", 1, "owner")
        for seed in owner_sessions:
            take(f"s{seed}-owner-quiet-1", f"Jarvis, {commands[0]}.", "owner", seed, "owner", commands[0])
        take("s2-other-quiet-1", f"Jarvis, {commands[0]}.", "impostor", 2, "other", commands[0])
        take("s2-owner-quiet-2", f"Jarvis, {commands[0]}.", "owner", 2, "owner", commands[0], ["clipped"])
        meta = dict(schemaVersion=1, simulated=True, takes=takes,
                    consents=[dict(session=t, speaker=s, timestamp="2026-01-01T00:00:00Z")
                              for t, s in [(1, "owner"), (2, "owner"), (2, "other")]])
        path = Path(tmp) / "capture.zip"
        with zipfile.ZipFile(path, "w") as packed:
            packed.writestr("manifest.json", json.dumps(meta))
            for t in takes:
                packed.writestr(t["file"], voice.getvalue())
            if extra:
                packed.writestr(extra, b"no")
        return path

    def test_capture_uses_repo_prompts(self):
        import re

        enrollment, commands = capture.protocol()
        swift = (Path(SCRIPTS) / "voice-capture/record-tonystark-voice.sh").read_text()
        shipped = (Path(SCRIPTS).parent / "Sources/Voice/Enrollment.swift").read_text()
        for source, name, expected in [(swift, "enrollment", enrollment), (swift, "commands", commands),
                                       (shipped, "standard", enrollment)]:
            values = re.search(rf"let {name} = \[(.*?)\]", source, re.S).group(1)
            self.assertEqual(re.findall(r'"([^"]+)"', values), expected)

    def test_session_split_keeps_session_one_enrollment_and_separates_impostor(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            source = self.fixture(tmp)
            output = Path(tmp) / "corpus"
            capture.convert(source, output, allow_simulated=True)
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertEqual(manifest["seeds"], [1, 2])
            self.assertEqual(manifest["qualityExcluded"], ["s2-owner-quiet-2"])
            clips = manifest["clips"]
            for seed in (1, 2):
                self.assertEqual([c["captureSession"] for c in clips if c["seed"] == seed and
                                  c["role"] == "enroll"], [1] * 10)
            self.assertEqual([(c["speaker"], c["owner"]) for c in clips if c["role"] == "impostor"],
                             [("other", None)])
            self.assertTrue(all((output / c["file"]).is_file() for c in clips))

    def test_rejects_unexpected_zip_path_and_simulated_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "corpus"
            with self.assertRaisesRegex(ValueError, "simulated"):
                capture.convert(self.fixture(tmp), output)
            with self.assertRaisesRegex(ValueError, "not declared"):
                capture.convert(self.fixture(tmp, "../outside"), output, allow_simulated=True)
            self.assertFalse(output.exists())

    def test_accepts_exact_minimum_speech_and_excludes_short_take(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()) as log:
            source = self.fixture(tmp, speech_bounds={"s1-owner-quiet-1": (0.34, 0.58),
                                                     "s2-other-quiet-1": (0.34, 0.56)})
            output = Path(tmp) / "corpus"
            capture.convert(source, output, allow_simulated=True)
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertIn("s1-owner-quiet-1", [c["id"] for c in manifest["clips"]])
            self.assertIn("s2-other-quiet-1", manifest["qualityExcluded"])
            self.assertIn("Warning: excluding s2-other-quiet-1", log.getvalue())

    def test_imports_impostor_only_session_but_requires_some_owner_commands(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            output = Path(tmp) / "corpus"
            with self.assertRaisesRegex(ValueError, "at least one usable owner command"):
                capture.convert(self.fixture(tmp, owner_sessions=()), output, allow_simulated=True)
            capture.convert(self.fixture(tmp, owner_sessions=(1,)), output, allow_simulated=True)
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertEqual(manifest["seeds"], [1, 2])
            self.assertEqual([(c["role"], c["seed"]) for c in manifest["clips"] if c["role"] != "enroll"],
                             [("owner", 1), ("impostor", 2)])

SIG = base64.b64encode(bytes(64)).decode()
KEY = base64.b64encode(bytes(range(1, 33))).decode()


def feed(**overrides):
    values = dict(version="7", short="1.2.0", date="Thu, 26 Nov 2026 12:00:00 +0000",
                  url="https://downloads.example.com/v1.2.0/TonyStark-1.2.0.dmg", length="14", sig=SIG, extra="")
    values.update(overrides)
    return textwrap.dedent("""\
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0"><channel>
          <item>
            <title>x</title><pubDate>{date}</pubDate>
            <sparkle:version>{version}</sparkle:version><sparkle:shortVersionString>{short}</sparkle:shortVersionString>{extra}
            <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
          </item>
        </channel></rss>""").format(**values)


class AppcastValidation(unittest.TestCase):
    def check(self, text, **kwargs):
        with tempfile.NamedTemporaryFile("w", suffix=".xml", delete=False) as handle:
            handle.write(text)
        try:
            return appcast.validate(handle.name, kwargs.get("archive"), kwargs.get("prefix"), kwargs.get("channel"))
        finally:
            os.unlink(handle.name)

    def test_a_good_feed_passes(self):
        self.assertEqual(self.check(feed()), [])

    def test_each_defect_is_reported(self):
        cases = {
            "http url": feed(url="http://example.com/a.dmg"),
            "credentials": feed(url="https://user:pw@example.com/a.dmg"),
            "no signature": feed(sig=""),
            "short signature": feed(sig=base64.b64encode(bytes(32)).decode()),
            "not base64": feed(sig="!!!"),
            "bad length": feed(length="abc"),
            "zero length": feed(length="0"),
            "bad version": feed(version="v7"),
            "bad date": feed(date="yesterday"),
            "bad minimum": feed(extra="<sparkle:minimumSystemVersion>14</sparkle:minimumSystemVersion>"),
        }
        for name, text in cases.items():
            self.assertTrue(self.check(text), name)

    def test_structure_problems(self):
        self.assertTrue(self.check("<rss"))
        self.assertTrue(self.check('<feed version="2.0"/>'))
        self.assertTrue(self.check('<rss version="2.0"><channel/></rss>'))
        self.assertTrue(self.check('<rss version="2.0"></rss>'))

    def test_duplicate_versions_are_caught(self):
        item = feed().split("<channel>")[1].split("</channel>")[0]
        doubled = feed().replace(item, item + item)
        self.assertTrue(any("twice" in p for p in self.check(doubled)))

    def test_length_must_match_the_archive_and_url_the_prefix(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = os.path.join(directory, "TonyStark-1.2.0.dmg")
            open(archive, "wb").write(b"x" * 14)
            self.assertEqual(self.check(feed(), archive=archive, prefix="https://downloads.example.com/v1.2.0/"), [])
            open(archive, "wb").write(b"x" * 15)
            self.assertTrue(any("size" in p for p in self.check(feed(), archive=archive)))
        self.assertTrue(self.check(feed(), prefix="https://elsewhere.example.com/"))

    def test_a_required_channel_must_be_present(self):
        self.assertTrue(self.check(feed(), channel="beta"))
        self.assertEqual(self.check(feed(extra="<sparkle:channel>beta</sparkle:channel>"), channel="beta"), [])


class ReleaseNotes(unittest.TestCase):
    def test_markdown_is_escaped_and_structured(self):
        html = appcast.markdown_to_html("# New\n- one <b>\n- two\n\npara & more\nline")
        self.assertIn("<h2>New</h2>", html)
        self.assertIn("<li>one &lt;b&gt;</li>", html)
        self.assertIn("<p>para &amp; more line</p>", html)
        self.assertNotIn("<b>", html)


class PlistTool(unittest.TestCase):
    def info(self, **environment):
        saved = dict(os.environ)
        for name in ("APP_VERSION", "BUILD_NUMBER", "SU_FEED_URL", "SU_PUBLIC_ED_KEY", "RELEASE", "BUILD_REVISION"):
            os.environ.pop(name, None)
        os.environ.update({"BUNDLE_ID": "tech.studyd.tonystark.gestures"})
        os.environ.update(environment)
        try:
            return plist.build_info()
        finally:
            os.environ.clear()
            os.environ.update(saved)

    def test_defaults_match_what_the_build_always_wrote(self):
        info = self.info()
        self.assertEqual(info["CFBundleShortVersionString"], "0.1.0")
        self.assertEqual(info["CFBundleVersion"], "1")
        self.assertEqual(info["LSMinimumSystemVersion"], "14.0")
        self.assertTrue(info["NSHighResolutionCapable"])
        self.assertIn("Camera frames are not recorded or uploaded.", info["NSCameraUsageDescription"])
        self.assertNotIn("SUPublicEDKey", info)

    def test_usage_strings_make_only_on_device_claims(self):
        info = self.info()
        for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
            text = info[key].lower()
            self.assertIn("on this", text)
            self.assertNotIn("cloud", text)
        self.assertIn("never uploaded", info["NSMicrophoneUsageDescription"])

    def test_automatic_update_checks_are_left_for_the_user_to_decide(self):
        info = self.info(SU_FEED_URL="https://example.com/a.xml", SU_PUBLIC_ED_KEY=KEY)
        self.assertNotIn("SUEnableAutomaticChecks", info)
        self.assertNotIn("SUAutomaticallyUpdate", info)
        self.assertEqual(info["SUFeedURL"], "https://example.com/a.xml")
        self.assertEqual(info["SUPublicEDKey"], KEY)

    def test_bad_inputs_stop_the_build(self):
        for environment in ({"APP_VERSION": "1.2.3.4"}, {"APP_VERSION": "v1"}, {"BUILD_NUMBER": "abc"},
                            {"SU_FEED_URL": "http://example.com/a.xml"}, {"SU_FEED_URL": "https://u:p@example.com/a.xml"},
                            {"SU_PUBLIC_ED_KEY": "zzz"}, {"SU_PUBLIC_ED_KEY": base64.b64encode(bytes(31)).decode()},
                            {"SU_PUBLIC_ED_KEY": base64.b64encode(bytes(32)).decode()}):
            with self.assertRaises(SystemExit, msg=str(environment)):
                self.info(**environment)

    def test_release_needs_a_feed_and_a_key(self):
        with self.assertRaises(SystemExit):
            self.info(RELEASE="1")
        with self.assertRaises(SystemExit):
            self.info(RELEASE="1", SU_FEED_URL="https://example.com/a.xml")
        self.assertIn("SUPublicEDKey", self.info(RELEASE="1", SU_FEED_URL="https://example.com/a.xml", SU_PUBLIC_ED_KEY=KEY))

    def test_entitlements_are_minimal_unless_relaxed(self):
        saved = dict(os.environ)
        try:
            for name in ("ENT_DISABLE_LIBRARY_VALIDATION", "ENT_ALLOW_JIT", "ENT_ALLOW_UNSIGNED_EXECUTABLE_MEMORY"):
                os.environ.pop(name, None)
            self.assertEqual(sorted(plist.build_entitlements()),
                             ["com.apple.security.device.audio-input", "com.apple.security.device.camera"])
            os.environ["ENT_ALLOW_JIT"] = "1"
            self.assertIn("com.apple.security.cs.allow-jit", plist.build_entitlements())
        finally:
            os.environ.clear()
            os.environ.update(saved)

    def test_the_bundle_id_in_release_conf_is_the_frozen_one(self):
        conf = open(os.path.join(SCRIPTS, "release.conf")).read()
        self.assertIn('BUNDLE_ID="tech.studyd.tonystark.gestures"', conf)


class LiveTestSteps(unittest.TestCase):
    def records(self):
        lines = open(os.path.join(SCRIPTS, "live-test.steps"), encoding="utf-8").read().splitlines()
        return [line.split("|") for line in lines if line.strip() and not line.startswith("#")]

    def test_every_record_is_well_formed_and_ids_are_unique(self):
        ids, section, tests = set(), None, {}
        for fields in self.records():
            kind = fields[0]
            self.assertIn(kind, ["S", "T", "A", "G", "C"], fields)
            expected = {"S": 6, "T": 4, "A": 3, "G": 3, "C": 3}[kind]
            self.assertEqual(len(fields), expected, fields)
            self.assertNotIn(fields[1], ids, "duplicate id %s" % fields[1])
            ids.add(fields[1])
            if kind == "S":
                section = fields[1]
                self.assertIn(fields[3], ("core", "full"))
                self.assertTrue(fields[2].isdigit())
                tests[section] = 0
            else:
                self.assertIsNotNone(section, "a step before any section")
                self.assertTrue(fields[1].startswith(section + "."), fields[1])
                if kind == "T":
                    tests[section] += 1
                    self.assertNotIn("TODO", fields[2] + fields[3])
                    self.assertTrue(fields[3].strip(), "step %s has no pass criterion" % fields[1])
        self.assertTrue(all(count or name == "pre" for name, count in tests.items()))

    def test_the_spec_features_are_all_covered(self):
        text = " ".join(" ".join(f) for f in self.records()).lower()
        for phrase in ("fist, palm, fist", "mission control", "clap twice", "two open palms", "grab", "scroll", "minimize", "esc",
                       "jarvis", "keychain", "hugging face", "enroll", "impostor", "guest", "confirm gesture", "move this window there", "re-enrollment", "30 varied commands",
                       "face", "external monitor", "tv or projector", "chair", "air-trackpad", "hud", "three monitors",
                       "gatekeeper", "check for updates", "permission", "diagnostics", "nettop", "onboarding", "calibration", "accessibility"):
            self.assertIn(phrase, text, phrase)


    def test_sections_keep_their_order_for_resuming(self):
        ids = [fields[1] for fields in self.records() if fields[0] == "S"]
        self.assertEqual(ids[-1], "update", "update replaces the app, so it stays last")
        self.assertEqual(ids[-2], "privacy", "privacy stays late, so its network check covers a long session")
        self.assertEqual(ids[0], "pre")
        self.assertLess(ids.index("onboard"), ids.index("point"), "the gesture sections follow the calibration")

    def test_calibration_rechecks_come_before_the_steps_that_need_a_calibration(self):
        section, first_step, rechecks = None, {}, {}
        for fields in self.records():
            if fields[0] == "S":
                section = fields[1]
            elif fields[0] == "C":
                rechecks.setdefault(section, []).append(fields[1])
                first_step.setdefault(fields[1], False)
            elif fields[0] == "T":
                for name in rechecks.get(section, []):
                    first_step[name] = True
        for needed in ("point", "actions", "twohand", "access", "face", "spatial", "voice"):
            self.assertIn(needed, rechecks, "no calibration re-check in " + needed)
        self.assertNotIn("onboard", rechecks, "setup is where the calibration is made")
        for section_id in ("point", "actions", "twohand", "access", "face"):
            self.assertEqual(rechecks[section_id], [section_id + ".recheck"])
        order = [fields[1] for fields in self.records()]
        self.assertLess(order.index("voice.recheck"), order.index("voice.risky"))
        self.assertLess(order.index("spatial.wired"), order.index("spatial.recheck"), "ask the wiring gate first")
        self.assertLess(order.index("spatial.recheck"), order.index("spatial.calibrate"))
        self.assertLess(order.index("point.recheck"), order.index("point.arm"))


def sample_session(**overrides):
    data = {"format": 1, "id": "20261128-100000", "created": 100, "updated": 100, "dry": True, "app": "", "selection": {"core": False, "only": ""},
            "sittings": [{"n": 1, "started": 100, "ended": None, "outcome": None, "resumed": False, "system": "macOS 14", "display": "", "app": {}}],
            "sections": {}, "answers": [], "superseded": [], "calibration": [], "cal_ok_at": 100, "finished": None}
    data.update(overrides)
    return data


class LiveTestSession(unittest.TestCase):
    def test_a_save_replaces_the_file_whole_and_keeps_the_previous_one(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "session-a.json")
            session.save(path, sample_session(updated=1), backup=False)
            session.save(path, sample_session(updated=2))
            self.assertEqual(sorted(os.listdir(tmp)), ["session-a.json", "session-a.json.bak"])
            self.assertEqual(session.load(path)["updated"], 2)
            with open(path + ".bak", encoding="utf-8") as handle:
                self.assertEqual(json.load(handle)["updated"], 1)

    def test_a_damaged_file_is_recovered_from_the_backup_or_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "session-a.json")
            session.save(path, sample_session(updated=1), backup=False)
            session.save(path, sample_session(updated=2))
            with open(path, "w") as handle:
                handle.write('{"broken')
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(session.load(path)["updated"], 1)
            self.assertIn("recovered from its backup", err.getvalue())
            self.assertEqual(session.load(path)["updated"], 1, "the recovered copy was written back")
            os.remove(path + ".bak")
            with open(path, "w") as handle:
                handle.write("")
            with self.assertRaises(session.SessionError):
                session.load(path)
            with self.assertRaises(session.SessionError):
                session.load(os.path.join(tmp, "missing.json"))

    def test_a_file_of_the_wrong_shape_is_rejected(self):
        for bad in ([], {}, {"format": 2}, sample_session(answers="x"), sample_session(answers=[{"step": 1}]),
                    sample_session(sections={"a": {"state": "weird"}}), sample_session(sittings=[{"started": "now"}]), sample_session(id="")):
            with self.assertRaises(session.SessionError, msg=bad):
                session.validate(bad)
        session.validate(sample_session())

    def test_selection_matches_core_and_section_flags(self):
        sections = [{"id": "a", "tier": "core"}, {"id": "b", "tier": "full"}, {"id": "c", "tier": "core"}]
        ids = lambda selection: [s["id"] for s in session.wanted(sections, selection)]
        self.assertEqual(ids({}), ["a", "b", "c"])
        self.assertEqual(ids({"core": True}), ["a", "c"])
        self.assertEqual(ids({"only": "b,c"}), ["b", "c"])
        self.assertEqual(ids({"core": True, "only": "b,c"}), ["c"])

    def test_a_changed_build_ignores_what_is_unknown_and_how_a_requirement_is_spaced(self):
        same = ("1.0", "10", 'identifier "x" and certificate leaf = H"AB"')
        self.assertFalse(session.identity_differs(same, same))
        self.assertFalse(session.identity_differs(same, ("1.0", "10", 'identifier x and certificate leaf = H"ab"')))
        self.assertFalse(session.identity_differs(same, ("", "", "")))
        self.assertTrue(session.identity_differs(same, ("1.0", "11", same[2])))
        self.assertTrue(session.identity_differs(same, ("1.1", "10", same[2])))
        self.assertTrue(session.identity_differs(same, ("1.0", "10", 'identifier "y"')))

    def test_latency_comes_only_from_windows_recorded_in_this_sessions_sections(self):
        line = "%s 60.0 fps · motion→action p50/p95 %.1f/%.1f ms (n=%d) · inference 8.0/9.5 · queue 0.5/1.0 · gesture 0.1/0.2\n"
        stamp = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
        base = 1800000000
        with tempfile.TemporaryDirectory() as tmp:
            log = os.path.join(tmp, "timing.log")
            with open(log, "w", encoding="utf-8") as handle:
                handle.write(line % (stamp(base - 86400), 500.0, 900.0, 9))
                handle.write(line % (stamp(base + 10), 10.0, 20.0, 4))
                handle.write(line % (stamp(base + 20), 14.0, 24.0, 0))
                handle.write(line % (stamp(base + 5000), 800.0, 900.0, 4))
                handle.write(line % (stamp(base + 7000), 30.0, 60.0, 6))
                handle.write("not a timing line\n")
            data = sample_session(sittings=[{}, {}], sections={
                "a": {"state": "done", "started": base, "ended": base + 60},
                "b": {"state": "done", "started": base + 6990, "ended": base + 7010},
                "stale": {"state": "done", "started": base + 5000, "ended": base + 5010, "stale": {"build": "9"}},
                "open": {"state": "open", "started": base + 8000}})
            lines = session.latency_lines(log, data)
            self.assertIn("2 five-second windows", lines[0])
            self.assertIn("10 samples", lines[0])
            self.assertIn("across 2 sittings", lines[0])
            self.assertIn("median 20.0 ms, worst window 30.0 ms", lines[1])
            self.assertIn("median 40.0 ms, worst window 60.0 ms", lines[2])
            self.assertIn("No timing log", session.latency_lines(os.path.join(tmp, "none.log"), data)[0])
            data["sections"] = {}
            self.assertIn("no windows", session.latency_lines(log, data)[0])


class LiveAutoSmokeTests(unittest.TestCase):
    def evaluate(self, smoke):
        with tempfile.TemporaryDirectory() as tmp:
            runner = liveauto.Runner(Path(tmp))
            path = Path(tmp) / "smoke.json"
            path.write_text(json.dumps(smoke), encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()):
                liveauto.evaluate_smoke(runner, path)
            return {check["id"]: check for check in runner.checks}

    def smoke(self, **overrides):
        data = {
            "schema": 1,
            "menus": [{"title": "Setup", "items": [{"title": "Set up owner voice…"}]},
                      {"title": "Voice", "items": [{"title": "Voice: not set up"}, {"title": "Set up voice…"}]}],
            "voiceStatus": "needsEnrollment",
            "setupVoiceButtonTitle": "Set up owner voice…",
            "setupVoiceStatus": "Voice: not set up",
            "helpLines": ["voice"] * 8,
            "radialItems": ["Help", "Mission Control"],
            "plugins": [],
            "diagnosticsReport": "redacted",
        }
        data.update(overrides)
        return data

    def test_setup_voice_surface_is_checked_in_the_running_app(self):
        checks = self.evaluate(self.smoke())
        self.assertEqual(checks["menu.setup-voice"]["status"], "passed")
        self.assertEqual(checks["setup.voice-row"]["status"], "passed")

    def test_setup_voice_surface_fails_when_the_row_or_status_is_missing(self):
        checks = self.evaluate(self.smoke(menus=[], setupVoiceButtonTitle="", setupVoiceStatus=""))
        self.assertEqual(checks["menu.setup-voice"]["status"], "failed")
        self.assertEqual(checks["setup.voice-row"]["status"], "failed")


class LiveTestSignals(unittest.TestCase):
    def start(self, tmp, *args):
        script = os.path.join(SCRIPTS, "live-test.sh")
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        return subprocess.Popen(["bash", script, "--dry-run", "--report-dir", tmp] + list(args), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, env=env, preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))

    def interrupt_at_second_prompt(self, sig):
        with tempfile.TemporaryDirectory() as tmp:
            process = self.start(tmp, "--section", "point,actions")
            try:
                process.stdin.write(b"p\n")
                process.stdin.flush()
                seen, deadline = b"", time.time() + 30
                while b"[point.still]" not in seen and time.time() < deadline:
                    if select.select([process.stdout], [], [], 1)[0]:
                        seen += os.read(process.stdout.fileno(), 4096)
                self.assertIn(b"[point.still]", seen)
                time.sleep(0.5)
                process.send_signal(sig)
                rest, _ = process.communicate(timeout=30)
            finally:
                process.kill()
                process.wait()
            output = (seen + rest).decode("utf-8", "replace")
            self.assertEqual(process.returncode, 0, output)
            self.assertIn("Progress saved to", output)
            self.assertIn("Resume with: bash", output)
            self.assertIn("minutes are left (point, actions)", output)
            self.assertEqual([name for name in os.listdir(tmp) if name.endswith(".md")], [])
            files = [name for name in os.listdir(tmp) if name.startswith("session-") and name.endswith(".json")]
            self.assertEqual(len(files), 1)
            with open(os.path.join(tmp, files[0]), encoding="utf-8") as handle:
                saved = json.load(handle)
            self.assertEqual([answer["step"] for answer in saved["answers"]], ["point.arm"])
            self.assertEqual(saved["sittings"][0]["outcome"], "paused")
            resumed = subprocess.run(["bash", os.path.join(SCRIPTS, "live-test.sh"), "--dry-run", "--report-dir", tmp, "--resume"],
                                     input=b"p\n" * 15, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            text = resumed.stdout.decode("utf-8", "replace")
            self.assertEqual(resumed.returncode, 0, text)
            self.assertIn("15 passed, 0 failed, 0 skipped", text)
            self.assertIn("interrupted after 1 answer", text)

    def test_ctrl_c_saves_progress_and_exits_cleanly(self):
        self.interrupt_at_second_prompt(signal.SIGINT)

    def test_a_terminate_signal_does_the_same(self):
        self.interrupt_at_second_prompt(signal.SIGTERM)


if __name__ == "__main__":
    unittest.main()
