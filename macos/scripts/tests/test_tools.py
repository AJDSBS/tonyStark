import base64
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest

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
            self.assertIn(kind, ["S", "T", "A", "G"], fields)
            expected = {"S": 6, "T": 4, "A": 3, "G": 3}[kind]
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


if __name__ == "__main__":
    unittest.main()
