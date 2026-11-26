# shellcheck shell=bash
# Helpers shared by the packaging scripts. Source it; it has no effect on its own.
# Written for the bash 3.2 that macOS ships: no associative arrays, no mapfile, no ${var,,}.

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../release.conf
. "$SCRIPTS_DIR/release.conf"

# Scripts change into macos/, so a path the caller typed is made absolute against where they were.
# Set caller_dir="$PWD" before the cd.
absolute_path() {
  case "$1" in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s/%s\n' "${caller_dir:-$PWD}" "$1" ;;
  esac
}

log() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

require_tool() {
  command -v "$1" >/dev/null 2>&1 || die "$1 was not found. ${2:-Install it and try again.}"
}

plist_tool() { python3 -I "$SCRIPTS_DIR/plist-tool.py" "$@"; }

# Sets SIGN_MODE (developer-id, dev or adhoc), SIGN_ID and TEAM_ID from the environment.
#   DEVELOPER_ID_APPLICATION  Developer ID Application identity (name or SHA-1): a distributable build.
#   APPLE_TEAM_ID             The ten-character team; taken from the identity name when it ends in (TEAMID).
#   SIGN_IDENTITY             A local identity for stable development signing.
# With neither identity the app is signed ad hoc, exactly as the build always was.
detect_signing_mode() {
  TEAM_ID="${APPLE_TEAM_ID:-}"
  if [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then
    SIGN_MODE=developer-id
    SIGN_ID="$DEVELOPER_ID_APPLICATION"
    if [ -z "$TEAM_ID" ]; then
      TEAM_ID="$(printf '%s' "$SIGN_ID" | sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p')"
    fi
    case "$TEAM_ID" in
      [A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9][A-Z0-9]) ;;
      *) die "A Developer ID build needs the ten-character team id. Set APPLE_TEAM_ID (or use an identity name that ends in (TEAMID))." ;;
    esac
  elif [ -n "${SIGN_IDENTITY:-}" ]; then
    SIGN_MODE=dev
    SIGN_ID="$SIGN_IDENTITY"
    TEAM_ID=""
  else
    SIGN_MODE=adhoc
    SIGN_ID="-"
    TEAM_ID=""
  fi
}

# The SHA-1 of a local signing certificate, from its name or from the hash itself.
certificate_sha1() {
  local identity="$1" found
  if printf '%s' "$identity" | grep -Eq '^[0-9A-Fa-f]{40}$'; then
    printf '%s\n' "$identity" | tr 'a-f' 'A-F'
    return 0
  fi
  require_tool security "This is a macOS tool."
  if [ -n "${SIGNING_KEYCHAIN:-}" ]; then
    found="$(security find-certificate -c "$identity" -Z "$SIGNING_KEYCHAIN" 2>/dev/null | awk '/^SHA-1 hash:/ {print $3; exit}')"
  else
    found="$(security find-certificate -c "$identity" -Z 2>/dev/null | awk '/^SHA-1 hash:/ {print $3; exit}')"
  fi
  [ -n "$found" ] || die "No certificate named '$identity' was found in the keychain."
  printf '%s\n' "$found" | tr 'a-f' 'A-F'
}

# The designated requirement the app must carry so permission grants survive an update.
#   developer-id  our bundle id, signed by an Apple-issued certificate of our team.
#   dev           our bundle id and that exact local certificate.
#   adhoc         none: an ad hoc signature can only name one exact build.
expected_requirement() {
  case "$SIGN_MODE" in
    developer-id) printf 'identifier "%s" and anchor apple generic and certificate leaf[subject.OU] = "%s"\n' "$BUNDLE_ID" "$TEAM_ID" ;;
    dev) printf 'identifier "%s" and certificate leaf = H"%s"\n' "$BUNDLE_ID" "$(certificate_sha1 "$SIGN_ID")" ;;
    *) return 1 ;;
  esac
}

# Quotes and spaces are not significant, and codesign may print them differently than we wrote them.
normalize_requirement() { tr -d '"[:space:]' | tr 'A-F' 'a-f'; }

# The designated requirement of a signed item, as codesign reports it.
read_requirement() {
  codesign -d -r- "$1" 2>&1 | sed -n 's/^[# ]*designated => //p' | head -n 1
}

# Only 1 to 4 dotted numbers are accepted, so a version can never carry anything surprising.
check_version() {
  printf '%s' "$2" | grep -Eq "$3" || die "$1 '$2' is not valid."
}
