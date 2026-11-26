#!/bin/bash
# Adds a release to the Sparkle appcast and signs it with the EdDSA private key.
#   make-appcast.sh --dmg FILE.dmg --url-prefix URL [--notes FILE.md|.html] [--channel stable|beta]
#                   [--existing appcast.xml] [--out DIR] [--dry-run]
# The private key comes from SPARKLE_PRIVATE_KEY (the base64 text 'generate_keys -x' exports) or, on a Mac
# that holds it in the Keychain, from the Keychain item named by SPARKLE_KEYCHAIN_ACCOUNT. It is passed to
# generate_appcast on standard input and never printed or written to disk.
# SPARKLE_BIN names the folder with Sparkle's tools; by default the one SwiftPM downloaded is used.
# --url-prefix is where the disk image will be downloaded from, ending in a slash. --existing carries the
# earlier releases over, so the feed keeps its history. --channel beta marks the new item as beta-only.
set -euo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")/.."
# shellcheck source=lib/common.sh
. scripts/lib/common.sh

dmg=""; prefix=""; notes=""; channel="stable"; existing=""; out="build/appcast"; dry_run=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dmg) dmg="$(absolute_path "${2:-}")"; shift 2 ;;
    --url-prefix) prefix="${2:-}"; shift 2 ;;
    --notes) notes="$(absolute_path "${2:-}")"; shift 2 ;;
    --channel) channel="${2:-}"; shift 2 ;;
    --existing) existing="$(absolute_path "${2:-}")"; shift 2 ;;
    --out) out="$(absolute_path "${2:-}")"; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) die "Unknown option $1" ;;
  esac
done
[ -f "$dmg" ] || die "--dmg FILE.dmg is required and must exist."
case "$prefix" in https://*/) ;; *) die "--url-prefix must be an https URL ending in a slash." ;; esac
case "$channel" in stable|beta) ;; *) die "--channel must be stable or beta." ;; esac
[ -z "$notes" ] || [ -f "$notes" ] || die "The notes file $notes does not exist."
[ -z "$existing" ] || [ -f "$existing" ] || die "The existing appcast $existing does not exist."

tool="${SPARKLE_BIN:-}"
if [ -z "$tool" ]; then
  found="$(find .build/artifacts -name generate_appcast -type f 2>/dev/null | head -n 1)"
  [ -z "$found" ] || tool="$(dirname "$found")"
fi
if [ -z "$tool" ] || [ ! -x "$tool/generate_appcast" ]; then
  die "Sparkle's generate_appcast was not found. Run 'swift package resolve', or set SPARKLE_BIN to the folder that holds it."
fi

work="$out/work"
rm -rf "$work"
mkdir -p "$work"
cp "$dmg" "$work/"
archive="$work/$(basename "$dmg")"
if [ -n "$existing" ]; then cp "$existing" "$work/appcast.xml"; fi
if [ -n "$notes" ]; then
  python3 -I scripts/appcast-tool.py notes "$notes" "${archive%.dmg}.html"
fi

args=(--download-url-prefix "$prefix" --embed-release-notes --maximum-versions 0)
if [ "$channel" = beta ]; then args+=(--channel beta); fi
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  key_args=(--ed-key-file -)
elif [ -n "${SPARKLE_KEYCHAIN_ACCOUNT:-}" ]; then
  key_args=(--account "$SPARKLE_KEYCHAIN_ACCOUNT")
elif [ "$dry_run" = 1 ]; then
  key_args=()
else
  die "No signing key. Set SPARKLE_PRIVATE_KEY (or SPARKLE_KEYCHAIN_ACCOUNT on a Mac that holds the key). docs/release.md explains how to create it."
fi

if [ "$dry_run" = 1 ]; then
  log "Dry run. Would run: $tool/generate_appcast ${args[*]} ${key_args[*]:-} $work"
  exit 0
fi
log "Generating the appcast ($channel channel)"
set +x
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  printf '%s' "$SPARKLE_PRIVATE_KEY" | "$tool/generate_appcast" "${args[@]}" "${key_args[@]}" "$work"
else
  "$tool/generate_appcast" "${args[@]}" "${key_args[@]}" "$work"
fi
[ -f "$work/appcast.xml" ] || die "generate_appcast did not produce appcast.xml."
cp "$work/appcast.xml" "$out/appcast.xml"
validate_args=("$out/appcast.xml" --archive "$archive" --url-prefix "$prefix")
if [ "$channel" = beta ]; then validate_args+=(--require-channel beta); fi
python3 -I scripts/appcast-tool.py validate "${validate_args[@]}"
printf 'Appcast: %s\n' "$out/appcast.xml"
