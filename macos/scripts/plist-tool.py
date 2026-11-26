#!/usr/bin/env python3
"""Writes and reads the property lists the packaging scripts need, with the standard library only.

  plist-tool.py info OUT              Info.plist, from the environment (see below)
  plist-tool.py entitlements OUT      hardened-runtime entitlements, from the environment
  plist-tool.py get FILE KEY          prints one top-level value; FILE - reads standard input
  plist-tool.py has-true FILE KEY     exit 0 when the value is true; FILE - reads standard input
  plist-tool.py keys FILE             prints the top-level keys
  plist-tool.py check-key VALUE       exit 0 when VALUE is a plausible Sparkle public key
"""
import base64
import binascii
import os
import plistlib
import re
import sys
from urllib.parse import urlparse

CAMERA = (
    "Track your hand locally to preview gestures and control Mac windows. "
    "Camera frames are not recorded or uploaded."
)
MICROPHONE = (
    "Listen on this Mac for the wake word \u201cJarvis\u201d and your voice commands, and recognize your voice "
    "so only you can give them. Audio is processed on this Mac, is not recorded, and is never uploaded."
)
SPEECH = (
    "Turn your spoken commands into actions using speech recognition on this Mac. "
    "Recognition runs on this device and your speech is not sent to Apple or anyone else."
)


def public_key_problem(value):
    if not value:
        return "is empty"
    try:
        raw = base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError):
        return "is not base64"
    if len(raw) != 32:
        return "is %d bytes, an Ed25519 public key is 32" % len(raw)
    if not any(raw):
        return "is all zeros"
    return None


def env(name, default=""):
    return os.environ.get(name, default).strip()


def build_info():
    version = env("APP_VERSION", "0.1.0")
    build = env("BUILD_NUMBER", "1")
    if not re.fullmatch(r"[0-9]+(\.[0-9]+){1,2}", version):
        sys.exit("error: APP_VERSION '%s' must be two or three dotted numbers, such as 1.2.0." % version)
    if not re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", build):
        sys.exit("error: BUILD_NUMBER '%s' must be one to three dotted numbers." % build)
    feed = env("SU_FEED_URL")
    key = env("SU_PUBLIC_ED_KEY")
    release = env("RELEASE") == "1"
    parsed = urlparse(feed)
    if feed and (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password):
        sys.exit("error: SU_FEED_URL must be an https URL without credentials.")
    if key and public_key_problem(key):
        sys.exit("error: SU_PUBLIC_ED_KEY %s." % public_key_problem(key))
    if release and not feed:
        sys.exit("error: a release build needs SU_FEED_URL.")
    if release and not key:
        sys.exit("error: a release build needs SU_PUBLIC_ED_KEY. Generate the key pair with Sparkle's generate_keys "
                 "and put the public half in scripts/release.conf or the SU_PUBLIC_ED_KEY variable (docs/release.md).")
    info = {
        "CFBundleExecutable": env("EXECUTABLE_NAME", "TonyStark"),
        "CFBundleIdentifier": env("BUNDLE_ID"),
        "CFBundleName": env("APP_NAME", "Tony Stark"),
        "CFBundleDisplayName": env("APP_NAME", "Tony Stark"),
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "LSMinimumSystemVersion": "14.0",
        "LSApplicationCategoryType": "public.app-category.productivity",
        "NSHighResolutionCapable": True,
        "NSCameraUsageDescription": CAMERA,
        "NSMicrophoneUsageDescription": MICROPHONE,
        "NSSpeechRecognitionUsageDescription": SPEECH,
        "SUVerifyUpdateBeforeExtraction": True,
    }
    if not info["CFBundleIdentifier"]:
        sys.exit("error: BUNDLE_ID is not set.")
    revision = env("BUILD_REVISION")
    if re.fullmatch(r"[0-9a-f]{7,40}", revision):
        info["TonyStarkBuildRevision"] = revision
    if feed:
        info["SUFeedURL"] = feed
    if key:
        info["SUPublicEDKey"] = key
    return info


def build_entitlements():
    entitlements = {
        "com.apple.security.device.camera": True,
        "com.apple.security.device.audio-input": True,
    }
    relaxations = {
        "ENT_DISABLE_LIBRARY_VALIDATION": "com.apple.security.cs.disable-library-validation",
        "ENT_ALLOW_JIT": "com.apple.security.cs.allow-jit",
        "ENT_ALLOW_UNSIGNED_EXECUTABLE_MEMORY": "com.apple.security.cs.allow-unsigned-executable-memory",
    }
    for variable, key in relaxations.items():
        if env(variable) == "1":
            entitlements[key] = True
    return entitlements


def load(path):
    data = sys.stdin.buffer.read() if path == "-" else open(path, "rb").read()
    return plistlib.loads(data)


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    command, target = argv[1], argv[2]
    if command in ("info", "entitlements"):
        content = build_info() if command == "info" else build_entitlements()
        with open(target, "wb") as handle:
            plistlib.dump(content, handle, fmt=plistlib.FMT_XML, sort_keys=True)
        return 0
    if command == "check-key":
        problem = public_key_problem(target.strip())
        if problem:
            print("The public key " + problem + ".", file=sys.stderr)
        return 1 if problem else 0
    try:
        content = load(target)
    except Exception as error:
        print("error: cannot read property list %s: %s" % (target, error), file=sys.stderr)
        return 2
    if command == "keys":
        print("\n".join(sorted(content)))
        return 0
    if len(argv) < 4:
        sys.exit(__doc__)
    value = content.get(argv[3])
    if command == "get":
        if value is None:
            return 1
        print(value)
        return 0
    if command == "has-true":
        return 0 if value is True else 1
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
