#!/usr/bin/env bash
# Checks that every expected release artifact exists and passes verification.
# Rule: "A release is complete only when every expected artifact exists and
# passes verification" (any-tech.md), and "Verify the shipped artifact in the
# release job" (apple.md).
#
# Usage: verify-release-artifacts.sh <artifact>...
#
# Every argument must exist and be non-empty. Apple artifacts are also
# verified, on macOS only:
#   .app  codesign --verify --deep --strict, stapler validate, spctl --assess
#   .dmg  codesign --verify, stapler validate, spctl --assess (open)
#   .pkg  pkgutil --check-signature, stapler validate, spctl --assess (install)
#   .zip  each .app inside: the same as a .app. A zip with no .app inside is a
#         plain artifact, checked on any OS.
# An Apple artifact checked on another OS fails, so a release job on Linux
# can't pass it unverified. Reading a zip's contents needs unzip.
#
# Exits 0 when every artifact passes, 1 when any fails, 2 on bad usage.

set -u

if [ "$#" -eq 0 ]; then
  echo "usage: verify-release-artifacts.sh <artifact>..." >&2
  exit 2
fi

FAILED=0
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok: $1"; }

is_macos() { [ "$(uname -s)" = "Darwin" ]; }

check_app() {
  local app=$1 label=$2
  codesign --verify --deep --strict "$app" >/dev/null 2>&1 || { fail "$label: codesign --verify failed"; return; }
  spctl --assess --type execute "$app" >/dev/null 2>&1 || { fail "$label: spctl --assess failed"; return; }
  pass "$label: signed and accepted"
}

check_stapled() {
  local path=$1 label=${2:-$1}
  xcrun stapler validate "$path" >/dev/null 2>&1 || { fail "$label: no valid notarization ticket stapled"; return 1; }
}

for artifact in "$@"; do
  if [ ! -e "$artifact" ]; then
    fail "$artifact: missing"
    continue
  fi
  if [ -f "$artifact" ] && [ ! -s "$artifact" ]; then
    fail "$artifact: empty"
    continue
  fi

  case "$artifact" in
    *.zip)
      if ! listing=$(unzip -Z1 "$artifact" 2>/dev/null); then
        fail "$artifact: can't be read as a zip"
        continue
      fi
      if ! printf '%s\n' "$listing" | grep -Eq '(^|/)[^/]+\.app/'; then
        pass "$artifact: present (no app inside)"
        continue
      fi
      ;;
    *.app|*.app/|*.dmg|*.pkg) ;;
    *) pass "$artifact: present"; continue ;;
  esac

  if ! is_macos; then
    fail "$artifact: Apple artifacts can only be verified on macOS"
    continue
  fi

  case "$artifact" in
    *.app|*.app/)
      check_stapled "$artifact" && check_app "$artifact" "$artifact"
      ;;
    *.dmg)
      codesign --verify "$artifact" >/dev/null 2>&1 || { fail "$artifact: codesign --verify failed"; continue; }
      check_stapled "$artifact" || continue
      spctl --assess --type open --context context:primary-signature "$artifact" >/dev/null 2>&1 \
        || { fail "$artifact: spctl --assess failed"; continue; }
      pass "$artifact: signed, stapled and accepted"
      ;;
    *.pkg)
      pkgutil --check-signature "$artifact" >/dev/null 2>&1 || { fail "$artifact: pkgutil --check-signature failed"; continue; }
      check_stapled "$artifact" || continue
      spctl --assess --type install "$artifact" >/dev/null 2>&1 || { fail "$artifact: spctl --assess failed"; continue; }
      pass "$artifact: signed, stapled and accepted"
      ;;
    *.zip)
      tmp=$(mktemp -d)
      if ! ditto -x -k "$artifact" "$tmp" >/dev/null 2>&1; then
        fail "$artifact: can't be unpacked"
        rm -rf "$tmp"
        continue
      fi
      found=0
      while IFS= read -r app; do
        [ -n "$app" ] || continue
        found=1
        label="$artifact: ${app#"$tmp"/}"
        check_stapled "$app" "$label" && check_app "$app" "$label"
      done <<EOF_APPS
$(find "$tmp" -maxdepth 3 -type d -name '*.app' -prune)
EOF_APPS
      [ "$found" = 1 ] || fail "$artifact: lists an app but none unpacked"
      rm -rf "$tmp"
      ;;
  esac
done

exit "$FAILED"
