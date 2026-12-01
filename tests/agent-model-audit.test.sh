#!/usr/bin/env bash
set -uo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
sandbox="$(mktemp -d)"
failures=0
trap 'rm -rf "$sandbox"' EXIT

agent_model_audit="$repository_root/agent-model-audit"
jq_folder="$(dirname "$(command -v jq)")"

expect() {
  local description="$1"
  shift
  if "$@"; then
    echo "ok: $description"
  else
    echo "FAIL: $description"
    failures=$((failures + 1))
  fi
}

run_audit() {
  env -i PATH="$jq_folder:/usr/bin:/bin" HOME="$1" "$agent_model_audit" > "$sandbox/output" 2>&1
}

has_line() {
  grep -qx "$1" "$sandbox/output"
}

configured_home="$sandbox/configured"
mkdir -p "$configured_home/.claude" "$configured_home/.cache/token-ledger/sessions"
cat > "$configured_home/.claude/settings.json" <<'JSON'
{ "model": "opus", "env": { "GUARDS_DELEGATE_MODEL": "sonnet", "ANTHROPIC_BASE_URL": "https://proxy.example" } }
JSON
cat > "$configured_home/.claude/agent-models.json" <<'JSON'
{ "harness:reviewer": "opus" }
JSON
cat > "$configured_home/.cache/token-ledger/sessions/first.json" <<'JSON'
{
  "main": { "claude-opus-5-5": { "cacheRead": 10, "cacheWrite": 1, "output": 3 } },
  "subagents": { "claude-haiku-5-5": { "cacheRead": 5, "cacheWrite": 2, "output": 1 } },
  "tasks": [ { "workers": [
    { "agentType": "harness:context-scout", "requestedModel": "haiku" },
    { "agentType": "harness:reviewer", "requestedModel": "sonnet" }
  ] } ]
}
JSON
cat > "$configured_home/.cache/token-ledger/sessions/second.json" <<'JSON'
{
  "main": { "claude-opus-5-5": { "cacheRead": 20, "cacheWrite": 2, "output": 4 } },
  "tasks": [ { "workers": [ { "agentType": "harness:context-scout", "requestedModel": "sonnet" } ] }, {} ]
}
JSON

run_audit "$configured_home"
expect "prints the default model" has_line "model: opus"
expect "prints the delegation model from settings" has_line "GUARDS_DELEGATE_MODEL: sonnet"
expect "prints unset for a setting that is missing" has_line "CLAUDE_CODE_SUBAGENT_MODEL: unset"
expect "keeps the proxy address out of the output" bash -c "! grep -q proxy.example '$sandbox/output'"
expect "prints each saved agent model" has_line "harness:reviewer: opus"
expect "counts calls by agent and requested model" has_line "2 harness:context-scout haiku=1 sonnet=1"
expect "counts reviewer calls against all calls" has_line "reviewer calls: 1 of 3"
expect "totals main tokens by model" has_line "claude-opus-5-5 sessions=2 cacheRead=30 cacheWrite=3 output=7"
expect "totals subagent tokens by model" has_line "claude-haiku-5-5 sessions=1 cacheRead=5 cacheWrite=2 output=1"

empty_home="$sandbox/empty"
mkdir -p "$empty_home"
run_audit "$empty_home"
expect "says when there is no settings file" has_line "no settings file"
expect "says when no agent model is saved" has_line "none saved"
expect "says when the ledger has no sessions" has_line "no ledger sessions"

exit "$failures"
