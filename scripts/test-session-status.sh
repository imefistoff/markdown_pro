#!/bin/bash
# Tests for MarkdownPro/Hooks/session-status.sh.

set -u

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hook="${repo_root}/MarkdownPro/Hooks/session-status.sh"
failures=0

fail() {
  printf 'FAIL: %s\n' "$1"
  printf '  expected: %s\n' "$2"
  printf '  actual:   %s\n' "$3"
  failures=$((failures + 1))
}

pass() { printf 'ok: %s\n' "$1"; }

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
status_dir="${sandbox}/Library/Application Support/MarkdownPro/sessions"

session="11111111-2222-3333-4444-555555555555"

# 1: no session id means no file and no failure
HOME="$sandbox" MARKDOWNPRO_SESSION="" "$hook" working
if [ -d "$status_dir" ] && [ -n "$(ls -A "$status_dir" 2>/dev/null)" ]; then
  fail "ungated session writes nothing" "empty" "$(ls -A "$status_dir" 2>/dev/null)"
else
  pass "ungated session writes nothing"
fi

# 2: a gated session writes the state as the first field
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook" working
actual="$(cut -d' ' -f1 < "${status_dir}/${session}.status" 2>/dev/null)"
[ "$actual" = "working" ] && pass "writes the state" || fail "writes the state" "working" "$actual"

# 3: the second field parses as a UTC timestamp
stamp="$(cut -d' ' -f2 < "${status_dir}/${session}.status")"
case "$stamp" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*Z) pass "writes a UTC timestamp" ;;
  *) fail "writes a UTC timestamp" "ISO-8601 Z" "$stamp" ;;
esac

# 4: a later event overwrites in place, leaving exactly one file
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook" blocked
count="$(ls -1 "$status_dir" | wc -l | tr -d ' ')"
actual="$(cut -d' ' -f1 < "${status_dir}/${session}.status")"
[ "$count" = "1" ] && [ "$actual" = "blocked" ] \
  && pass "overwrites in place" || fail "overwrites in place" "1 file, blocked" "$count files, $actual"

# 5: no temporary file survives
if ls "$status_dir" | grep -q '\.tmp'; then
  fail "leaves no temp file" "none" "$(ls "$status_dir" | grep '\.tmp')"
else
  pass "leaves no temp file"
fi

# 6: a session id that is not a uuid is refused, so no path can be traversed
HOME="$sandbox" MARKDOWNPRO_SESSION="../../escape" "$hook" working
[ ! -e "${sandbox}/Library/Application Support/escape.status" ] \
  && pass "refuses a non-uuid session id" || fail "refuses a non-uuid session id" "no file" "file written"

# 7: a missing state argument is not an error
HOME="$sandbox" MARKDOWNPRO_SESSION="$session" "$hook"
status=$?
[ "$status" = "0" ] && pass "missing state exits 0" || fail "missing state exits 0" "0" "$status"

# 8: MARKDOWNPRO_SUPPORT_DIR redirects the status file to that folder
custom="${sandbox}/custom-support"
HOME="$sandbox" MARKDOWNPRO_SUPPORT_DIR="$custom" MARKDOWNPRO_SESSION="$session" "$hook" idle
actual="$(cut -d' ' -f1 < "${custom}/sessions/${session}.status" 2>/dev/null)"
[ "$actual" = "idle" ] && pass "support dir override" || fail "support dir override" "idle" "$actual"

printf '\n%s\n' "$([ "$failures" = "0" ] && echo 'all tests passed' || echo "$failures failing")"
exit "$failures"
