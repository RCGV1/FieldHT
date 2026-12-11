#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/macos_signing_identity.sh
unset SIGN_IDENTITY ALLOW_ADHOC_SIGNING
security() { printf '%s\n' "$inventory"; }
codesign() {
    if [[ "$*" == '-d --verbose=2 existing.app' ]]; then
        printf 'Authority=Apple Distribution: Example (EXAMPLE)\nAuthority=Apple Root CA\n' >&2
        printf 'Metadata=%065536d\n' 0 >&2
        return 0
    fi
    return 1
}
assert_identity() {
    local expected="$1" actual
    shift
    actual="$(select_macos_signing_identity "$@")" || { printf 'Identity selection failed\n' >&2; exit 1; }
    if [[ "$actual" != "$expected" ]]; then
        printf 'Expected identity %s, got %s\n' "$expected" "$actual" >&2; exit 1
    fi
}
inventory='  1) DISTRIBUTION "Apple Distribution: Example (EXAMPLE)"
  2) DEVELOPMENT "Apple Development: Example (EXAMPLE)"
  3) DEVELOPERID "Developer ID Application: Example (EXAMPLE)"'
assert_identity DEVELOPERID
assert_identity DISTRIBUTION existing.app
assert_identity DISTRIBUTION missing.app existing.app
inventory='  1) DEVELOPMENT "Apple Development: Example (EXAMPLE)"'
if select_macos_signing_identity existing.app >/dev/null 2>&1; then
    printf 'An unavailable existing identity must not silently switch certificates\n' >&2; exit 1
fi
inventory='  1) DISTRIBUTION "Apple Distribution: Example (EXAMPLE)"'
assert_identity DISTRIBUTION
inventory='  0 valid identities found'
if select_macos_signing_identity >/dev/null 2>&1; then printf 'Missing certificate should fail\n' >&2; exit 1; fi
SIGN_IDENTITY='Explicit Certificate'
assert_identity "$SIGN_IDENTITY" existing.app
SIGN_IDENTITY=-
if select_macos_signing_identity >/dev/null 2>&1; then printf 'Implicit ad-hoc signing should fail\n' >&2; exit 1; fi
ALLOW_ADHOC_SIGNING=1
assert_identity -
printf 'Signing identity tests passed.\n'
