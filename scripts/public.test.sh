#!/usr/bin/env bash
# Instance-config pins for public.sh: the feed name, the PR-feed pointer and the
# repo-prefix allowlist. No network, no GitHub.
#
#   bash scripts/public.test.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$here/public.sh"

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   — $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL — $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }

SECRET="CONFIDENTIAL-BOARD-MARKER-CODENAME-PLOVER"

fixture() {
  cat <<JSON
{
  "generated_at": "2026-12-13T00:00:00Z",
  "project": { "org": "someone", "number": 1, "title": "Desk" },
  "items": [
    { "repo": "someone/tool", "number": 1, "title": "a public issue", "type": "Issue",
      "url": "https://github.com/someone/tool/issues/1", "issue_state": "OPEN",
      "repo_private": false, "claimed": false, "labels": [],
      "fields": { "Status": "Todo", "Score": 2 } },
    { "repo": "someone/secret", "number": 2, "title": "$SECRET", "type": "Issue",
      "url": "https://github.com/someone/secret/issues/2", "issue_state": "OPEN",
      "repo_private": true, "claimed": false, "labels": [],
      "fields": { "Status": "Todo", "Score": 9 } }
  ]
}
JSON
}

out="$(fixture | bash "$SCRIPT")"
check "the default feed name is this org's" "$(jq -r .feed <<<"$out")" "front-desk-public"
check "the default PR pointer is this org's" "$(jq -r .pr_feed <<<"$out")" \
  "front-desk-prs-public (prs.bounded.tools) — PR rows live there, not here"
check "the private row is still dropped" "$(jq -r .item_count <<<"$out")" "1"
case "$out" in *"$SECRET"*) bad "the private title leaked" ;; *) ok "the private title does not appear" ;; esac

inst="$(fixture | FEED_NAME=someone-desk-public PR_FEED_POINTER=someone-desk-prs-public \
  FRONT_DESK_REPO_PREFIX=someone/ bash "$SCRIPT")"
check "an instance names its own feed" "$(jq -r .feed <<<"$inst")" "someone-desk-public"
check "and its own PR pointer" "$(jq -r .pr_feed <<<"$inst")" \
  "someone-desk-prs-public — PR rows live there, not here"
check "rows inside the prefix publish" "$(jq -r .item_count <<<"$inst")" "1"

set +e
err="$(fixture | FRONT_DESK_REPO_PREFIX=other/ bash "$SCRIPT" 2>&1 >/dev/null)"
rc=$?
set -e
check "a public row outside the prefix fails the run" "$([ "$rc" -ne 0 ] && echo yes || echo no)" "yes"
case "$err" in *"outside FRONT_DESK_REPO_PREFIX=other/: someone/tool"*) ok "and names the row's repo" ;; *) bad "and names the row's repo ($err)" ;; esac
case "$err" in *"$SECRET"*|*"someone/secret"*) bad "the error leaks the private row" ;; *) ok "the error names public rows only" ;; esac

echo
echo "public.test.sh: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
