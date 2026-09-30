#!/bin/bash
# SessionStart hook: prints the Markdown Pro board state for the current repo.
#
# Silence is the correct output for every failure and for every directory that
# maps to no project. A session must never fail to start because of a briefing,
# so every error path exits 0 with nothing on stdout.

set -u

support_dir="${MARKDOWNPRO_SUPPORT_DIR:-${HOME}/Library/Application Support/MarkdownPro}"
separator=$'\x1f'

# Mirrors Database.resolvedPath in Core for whichever folder it is given:
# explicit override, then the pointer file, then Prod. Any unrecognized pointer
# value means Prod. The release folder has no pointer after the dev app's first
# launch, so it resolves to Prod.
resolve_database() {
  if [ -n "${MARKDOWNPRO_DB:-}" ]; then
    printf '%s' "${MARKDOWNPRO_DB/#\~/$HOME}"
    return
  fi

  local environment="prod" pointer="${support_dir}/active-environment" raw
  if [ -r "$pointer" ]; then
    raw="$(tr -d '[:space:]' < "$pointer" 2>/dev/null)"
    case "$raw" in
      dev|test|prod) environment="$raw" ;;
    esac
  fi

  case "$environment" in
    dev)  printf '%s' "${support_dir}/markdownpro-dev.sqlite" ;;
    test) printf '%s' "${support_dir}/markdownpro-test.sqlite" ;;
    *)    printf '%s' "${support_dir}/markdownpro.sqlite" ;;
  esac
}

command -v sqlite3 >/dev/null 2>&1 || exit 0

database="$(resolve_database)"
[ -r "$database" ] || exit 0

query() {
  sqlite3 -readonly -separator "$separator" "$database" "$1" 2>/dev/null
}

session_directory="${CLAUDE_PROJECT_DIR:-$PWD}"

# The longest matching repo_path wins, so a nested project beats its parent.
# A session inside .claude/worktrees/<slug> matches the repo it came from.
project_id=""
project_name=""
longest_match=0
while IFS="$separator" read -r id name repo_path; do
  [ -n "$repo_path" ] || continue
  case "$session_directory" in
    "$repo_path"|"$repo_path"/*)
      if [ "${#repo_path}" -gt "$longest_match" ]; then
        longest_match="${#repo_path}"
        project_id="$id"
        project_name="$name"
      fi
      ;;
  esac
done < <(query "SELECT id, name, COALESCE(repo_path, '') FROM projects WHERE archived = 0;")

[ -n "$project_id" ] || exit 0

open_count="$(query "SELECT COUNT(*) FROM tasks
  WHERE project_id = ${project_id} AND status IN ('backlog', 'todo', 'in_progress');")"
[ -n "$open_count" ] && [ "$open_count" -gt 0 ] 2>/dev/null || exit 0

# Thresholds mirror the markdownpro-sweep skill.
stale_count="$(query "SELECT COUNT(*) FROM tasks
  WHERE project_id = ${project_id} AND (
        (attention IS NOT NULL AND attention <> '' AND status IN ('done', 'canceled'))
     OR (attention = 'executing'         AND julianday('now') - julianday(updated_at) > 1)
     OR (attention = 'ready_to_execute'  AND julianday('now') - julianday(updated_at) > 14)
     OR (attention = 'needs_review'      AND julianday('now') - julianday(updated_at) > 7)
  );")"

rows="$(query "SELECT t.id, t.status, COALESCE(t.priority, 'none'), t.title,
    COALESCE((SELECT d.kind || ' awaiting review, '
                     || CAST(julianday('now') - julianday(d.updated_at) AS INT) || 'd'
              FROM documents d
              WHERE d.task_id = t.id AND d.state = 'needs_review'
              ORDER BY d.updated_at LIMIT 1), '')
  FROM tasks t
  WHERE t.project_id = ${project_id}
    AND t.status IN ('backlog', 'todo', 'in_progress')
  ORDER BY CASE t.status WHEN 'in_progress' THEN 0 WHEN 'todo' THEN 1 ELSE 2 END,
           CASE COALESCE(t.priority, 'none')
                WHEN 'urgent' THEN 0 WHEN 'high' THEN 1 WHEN 'medium' THEN 2
                WHEN 'low' THEN 3 ELSE 4 END,
           t.id
  LIMIT 8;")"

printf '%s — %s open\n' "$project_name" "$open_count"

while IFS="$separator" read -r id status priority title marker; do
  [ -n "$id" ] || continue
  if [ "$priority" = "none" ]; then priority=""; fi
  if [ -n "$marker" ]; then
    printf '  #%-4s %-12s %-7s %s  [%s]\n' "$id" "$status" "$priority" "$title" "$marker"
  else
    printf '  #%-4s %-12s %-7s %s\n' "$id" "$status" "$priority" "$title"
  fi
done <<< "$rows"

if [ "$open_count" -gt 8 ]; then
  printf '  …and %s more\n' "$((open_count - 8))"
fi

if [ -n "$stale_count" ] && [ "$stale_count" -gt 0 ] 2>/dev/null; then
  if [ "$stale_count" -eq 1 ]; then
    printf '1 stale flag on this board — run /markdownpro-sweep\n'
  else
    printf '%s stale flags on this board — run /markdownpro-sweep\n' "$stale_count"
  fi
fi

exit 0
