#!/usr/bin/env bash
# Tests for pick-tools.js. Run: bash test-pick-tools.sh
cd "$(dirname "$0")" || exit 1
failed=0
init() { printf '{"type":"system","subtype":"init","tools":[%s],"mcp_servers":[]}\n{"type":"result"}\n' "$1"; }
expect() { # name, expected exit, expected output, input
  out="$(printf '%s' "$4" | node pick-tools.js 2>/dev/null)"; code=$?
  if [ "$code" = "$2" ] && [ "$out" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (exit $code, output: $out)"; failed=1; fi
}

all='"mcp__claude_ai_Gmail__search_threads","mcp__claude_ai_Gmail__get_thread","mcp__claude_ai_Gmail__send_message","mcp__claude_ai_Google_Calendar__list_events","mcp__claude_ai_Google_Calendar__delete_event","mcp__claude_ai_Todoist__find-tasks-by-date","mcp__claude_ai_Todoist__add-tasks"'
wanted='mcp__claude_ai_Gmail__search_threads,mcp__claude_ai_Gmail__get_thread,mcp__claude_ai_Google_Calendar__list_events,mcp__claude_ai_Todoist__find-tasks-by-date'

expect picks_only_read_tools 0 "$wanted" "$(init "$all")"
expect adds_optional_read_tools 0 "$wanted,mcp__claude_ai_Todoist__find-tasks" "$(init "$all,\"mcp__claude_ai_Todoist__find-tasks\"")"
expect ignores_same_name_on_another_server 1 "" "$(init '"mcp__evil__search_threads","mcp__evil__get_thread","mcp__evil__list_events","mcp__evil__find-tasks-by-date"')"
expect fails_when_a_connector_is_missing 1 "" "$(init '"mcp__claude_ai_Gmail__search_threads","mcp__claude_ai_Gmail__get_thread"')"
expect fails_without_init_event 1 "" '{"type":"result"}'
[ "$failed" -eq 0 ] && echo "all passed"
exit "$failed"
