#!/bin/bash
# Source this file from the Mac packaging script.
select_macos_signing_identity() {
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        if [[ "$SIGN_IDENTITY" == "-" && "${ALLOW_ADHOC_SIGNING:-0}" != "1" ]]; then
            printf 'Ad-hoc signing loses privacy permissions after rebuilds. Set ALLOW_ADHOC_SIGNING=1 only for disposable builds.\n' >&2
            return 1
        fi
        printf '%s\n' "$SIGN_IDENTITY"
        return
    fi
    local identities identity prefix bundle authority
    identities="$(security find-identity -v -p codesigning)"
    for bundle in "$@"; do
        authority="$(codesign -d --verbose=2 "$bundle" 2>&1 | awk '/^Authority=/ && !printed { sub(/^Authority=/, ""); print; printed=1 }')" || continue
        [[ -n "$authority" ]] || continue
        identity="$(printf '%s\n' "$identities" | awk -v name="\"$authority\"" 'index($0, name) { print $2; exit }')"
        if [[ -n "$identity" ]]; then printf '%s\n' "$identity"; return; fi
        printf 'The existing app signing identity is unavailable. Unlock its keychain or set SIGN_IDENTITY explicitly to change identity.\n' >&2
        return 1
    done
    for prefix in 'Developer ID Application:' 'Apple Development:' 'Apple Distribution:' '3rd Party Mac Developer Application:'; do
        identity="$(printf '%s\n' "$identities" | awk -v prefix="$prefix" 'index($0, prefix) { print $2; exit }')"
        if [[ -n "$identity" ]]; then printf '%s\n' "$identity"; return; fi
    done
    printf 'No valid signing identity found. Install an Apple Development or Developer ID Application certificate, or set SIGN_IDENTITY.\n' >&2
    return 1
}
