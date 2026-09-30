#!/bin/bash
# Tests for MarkdownPro/Hooks/session-briefing.sh.
# Each case builds a scratch database and runs the hook against it.

set -u

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hook="${repo_root}/MarkdownPro/Hooks/session-briefing.sh"
failures=0

fail() {
  printf 'FAIL: %s\n' "$1"
  printf '  expected: %s\n' "$2"
  printf '  actual:   %s\n' "$3"
  failures=$((failures + 1))
}

pass() { printf 'ok: %s\n' "$1"; }

# Builds a database with one project and the given task rows.
# $1 = db path, $2 = repo_path for the project, rest = SQL task inserts.
make_db() {
  local db="$1" repo_path="$2"
  shift 2
  sqlite3 "$db" "
    CREATE TABLE projects (id INTEGER PRIMARY KEY, name TEXT, archived INTEGER DEFAULT 0, repo_path TEXT);
    CREATE TABLE tasks (id INTEGER PRIMARY KEY, project_id INTEGER, title TEXT, status TEXT,
                        priority TEXT, attention TEXT, updated_at TEXT);
    CREATE TABLE documents (id INTEGER PRIMARY KEY, task_id INTEGER, kind TEXT, state TEXT, updated_at TEXT);
    INSERT INTO projects (id, name, archived, repo_path) VALUES (1, 'Test Project', 0, '${repo_path}');
  "
  local statement
  for statement in "$@"; do
    sqlite3 "$db" "$statement"
  done
}

# No `return 0` here: case 4 asserts the hook's own exit status, and a wrapper
# that always succeeds would make that assertion impossible to fail.
run_hook() {
  local dir="$1" db="$2" home="${3:-$HOME}"
  CLAUDE_PROJECT_DIR="$dir" MARKDOWNPRO_DB="$db" HOME="$home" bash "$hook" 2>/dev/null
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

now_minus_days() { date -u -v-"$1"d +%Y-%m-%dT%H:%M:%S.000Z; }

# --- Case 1: directory matches no project -> silent
db1="${tmp}/case1.sqlite"
make_db "$db1" "/some/other/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Anything', 'todo', 'high', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/unrelated" "$db1")"
if [ -z "$out" ]; then pass "no matching project is silent"; else
  fail "no matching project is silent" "" "$out"; fi

# --- Case 2: matching directory with open tasks -> briefing
db2="${tmp}/case2.sqlite"
make_db "$db2" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (7, 1, 'Fix the thing', 'todo', 'high', NULL, '$(now_minus_days 0)');" \
  "INSERT INTO tasks VALUES (8, 1, 'Old finished work', 'done', 'low', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo" "$db2")"
case "$out" in
  *"Test Project"*"1 open"*"#7"*"Fix the thing"*) pass "briefing lists open tasks" ;;
  *) fail "briefing lists open tasks" "header, then #7 Fix the thing" "$out" ;;
esac
case "$out" in
  *"#8"*) fail "done tasks are excluded" "no #8" "$out" ;;
  *) pass "done tasks are excluded" ;;
esac

# --- Case 3: matching project, clean board -> silent
db3="${tmp}/case3.sqlite"
make_db "$db3" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Finished', 'done', 'low', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo" "$db3")"
if [ -z "$out" ]; then pass "clean board is silent"; else
  fail "clean board is silent" "" "$out"; fi

# --- Case 4: database absent -> silent, exit 0
out="$(run_hook "${tmp}/repo" "${tmp}/does-not-exist.sqlite")"
status=$?
if [ -z "$out" ] && [ "$status" -eq 0 ]; then pass "absent database is silent and exits 0"; else
  fail "absent database is silent and exits 0" "empty, status 0" "'${out}', status ${status}"; fi

# --- Case 5: stale flags are counted
db5="${tmp}/case5.sqlite"
make_db "$db5" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Done but flagged', 'done', 'low', 'ready_to_execute', '$(now_minus_days 30)');" \
  "INSERT INTO tasks VALUES (2, 1, 'Ghost session', 'in_progress', 'high', 'executing', '$(now_minus_days 5)');" \
  "INSERT INTO tasks VALUES (3, 1, 'Armed long ago', 'todo', 'medium', 'ready_to_execute', '$(now_minus_days 20)');" \
  "INSERT INTO tasks VALUES (4, 1, 'Freshly armed', 'todo', 'medium', 'ready_to_execute', '$(now_minus_days 1)');"
out="$(run_hook "${tmp}/repo" "$db5")"
case "$out" in
  *"3 stale flags"*"markdownpro-sweep"*) pass "stale flags counted, sweep named" ;;
  *) fail "stale flags counted, sweep named" "3 stale flags ... markdownpro-sweep" "$out" ;;
esac

# --- Case 5b: exactly one stale flag reads as singular
db5b="${tmp}/case5b.sqlite"
make_db "$db5b" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Ghost session', 'in_progress', 'high', 'executing', '$(now_minus_days 5)');"
out="$(run_hook "${tmp}/repo" "$db5b")"
case "$out" in
  *"1 stale flag on this board"*) pass "one stale flag reads as singular" ;;
  *) fail "one stale flag reads as singular" "1 stale flag on this board" "$out" ;;
esac

# --- Case 6: a worktree under the repo still matches
db6="${tmp}/case6.sqlite"
make_db "$db6" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Worktree work', 'in_progress', 'high', NULL, '$(now_minus_days 0)');"
out="$(run_hook "${tmp}/repo/.claude/worktrees/task-63" "$db6")"
case "$out" in
  *"Worktree work"*) pass "worktree directory matches its repo" ;;
  *) fail "worktree directory matches its repo" "Worktree work" "$out" ;;
esac

# --- Case 7: dev-style folder: the pointer selects test over the dev default
fake_home="${tmp}/home"
dev_support="${tmp}/dev-flavor/MarkdownPro-Dev"
mkdir -p "$dev_support"
make_db "${dev_support}/markdownpro-dev.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Dev database task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
make_db "${dev_support}/markdownpro-test.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Test database task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
printf 'test' > "${dev_support}/active-environment"
out="$(env -u MARKDOWNPRO_DB MARKDOWNPRO_SUPPORT_DIR="$dev_support" CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Test database task"*) pass "pointer file selects the test database in a dev folder" ;;
  *) fail "pointer file selects the test database in a dev folder" "Test database task" "$out" ;;
esac

# --- Case 7b: dev-style folder with no pointer briefs from the dev database
rm "${dev_support}/active-environment"
out="$(env -u MARKDOWNPRO_DB MARKDOWNPRO_SUPPORT_DIR="$dev_support" CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Dev database task"*) pass "dev folder without pointer defaults to the dev database" ;;
  *) fail "dev folder without pointer defaults to the dev database" "Dev database task" "$out" ;;
esac

# --- Case 7c: dev-style folder with an unrecognized pointer (prod) still means dev
printf 'prod' > "${dev_support}/active-environment"
out="$(env -u MARKDOWNPRO_DB MARKDOWNPRO_SUPPORT_DIR="$dev_support" CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Dev database task"*) pass "dev folder rejects a prod pointer" ;;
  *) fail "dev folder rejects a prod pointer" "Dev database task" "$out" ;;
esac

# --- Setup for case 8: release folder with both databases and a stale dev pointer
support="${fake_home}/Library/Application Support/MarkdownPro"
mkdir -p "$support"
make_db "${support}/markdownpro-dev.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Stale dev task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
make_db "${support}/markdownpro.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Prod database task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
printf 'dev' > "${support}/active-environment"

# --- Case 8: the release folder is always prod, even with a stale dev pointer
out="$(env -u MARKDOWNPRO_DB CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="$fake_home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Prod database task"*) pass "release folder ignores a stale dev pointer" ;;
  *) fail "release folder ignores a stale dev pointer" "Prod database task" "$out" ;;
esac

# --- Case 9: MARKDOWNPRO_SUPPORT_DIR selects the folder holding the database
# (basename is not MarkdownPro, so it is a dev folder)
custom_support="${tmp}/custom-support"
mkdir -p "$custom_support"
make_db "${custom_support}/markdownpro-dev.sqlite" "${tmp}/repo" \
  "INSERT INTO tasks VALUES (1, 1, 'Custom folder task', 'todo', 'high', NULL, '$(now_minus_days 0)');"
printf 'dev' > "${custom_support}/active-environment"
out="$(env -u MARKDOWNPRO_DB MARKDOWNPRO_SUPPORT_DIR="$custom_support" CLAUDE_PROJECT_DIR="${tmp}/repo" HOME="${tmp}/empty-home" bash "$hook" 2>/dev/null)"
case "$out" in
  *"Custom folder task"*) pass "support dir override selects the database" ;;
  *) fail "support dir override selects the database" "Custom folder task" "$out" ;;
esac

printf '\n'
if [ "$failures" -eq 0 ]; then
  printf 'All cases passed.\n'
else
  printf '%d case(s) failed.\n' "$failures"
fi
exit "$failures"
