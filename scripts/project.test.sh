#!/usr/bin/env bash
# Paging pins for project.sh's fetch loop. No network, no GitHub, no token:
# `curl` and `sleep` are stubbed on PATH, so every request the script makes is
# recorded and every answer it gets is scripted.
#
#   bash scripts/project.test.sh
#
# WHAT IS PINNED. Every publish from 2026-11-26 failed with GitHub's `Something
# went wrong while executing your query` where a page of the board should have
# been. The fix asks for smaller pages and, when GitHub still cannot finish
# one, asks again from the same cursor for half as many items. Both halves are
# pinned here, and so are the bounds: retries that run out still FAIL the run,
# and an error that is not GitHub failing to finish is never retried at all.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$here/project.sh"

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   — $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL — $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3], got [$2])"; fi; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (output does not contain [$3])" ;; esac; }

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

# The stubs. `curl` records each request body and answers with the next
# scripted response (answer.1, answer.2, ...), falling back to answer.default.
# `sleep` records how long it was asked to wait and returns at once.
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
body=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -d) body="$2"; shift 2 ;;
    *)  shift ;;
  esac
done
n=$(( $(cat "$STUB_DIR/calls") + 1 ))
echo "$n" > "$STUB_DIR/calls"
printf '%s\n' "$body" >> "$STUB_DIR/requests.jsonl"
if [ -f "$STUB_DIR/answer.$n" ]; then cat "$STUB_DIR/answer.$n"; else cat "$STUB_DIR/answer.default"; fi
STUB
cat > "$tmp/bin/sleep" <<'STUB'
#!/usr/bin/env bash
echo "$1" >> "$STUB_DIR/sleeps"
STUB
chmod +x "$tmp/bin/curl" "$tmp/bin/sleep"

# One page of the board: $1 is its endCursor, $2 its hasNextPage, and the rest
# are the issue numbers on it.
page() {
  local cursor="$1" next="$2"; shift 2
  jq -nc --arg c "$cursor" --argjson next "$next" '
    {data: {organization: {projectV2: {title: "Front Desk", items: {
      pageInfo: {hasNextPage: $next, endCursor: $c},
      nodes: [ $ARGS.positional[] | {
        id: ("PVTI_" + .), isArchived: false, fieldValues: {nodes: []},
        content: {__typename: "Issue", number: tonumber, title: ("issue " + .),
                  url: ("https://github.com/bounded-systems/alpha/issues/" + .),
                  state: "OPEN",
                  repository: {nameWithOwner: "bounded-systems/alpha", isPrivate: false},
                  assignees: {nodes: []}, labels: {nodes: []}}}]}}}}}' --args "$@"
}

# GitHub's own words from run 46979217239, and an error of a different kind.
BUSY='{"errors":[{"message":"Something went wrong while executing your query on 2026-12-02T21:54:13Z. Please include `EBC1:E440E:4446F:6CCC0:6B109383` when reporting this issue."}]}'
SCOPES='{"errors":[{"type":"INSUFFICIENT_SCOPES","message":"Your token has not been granted the required scopes to execute this query."}]}'

out=""; err=""; rc=0
scenario() {
  rm -rf "$tmp/s"; mkdir -p "$tmp/s"
  echo 0 > "$tmp/s/calls"; : > "$tmp/s/requests.jsonl"; : > "$tmp/s/sleeps"
}
# run [VAR=value ...] — the script against the scripted answers.
run() {
  set +e
  out="$(env PATH="$tmp/bin:$PATH" STUB_DIR="$tmp/s" "$@" bash "$SCRIPT" 2>"$tmp/s/stderr")"
  rc=$?
  set -e
  err="$(cat "$tmp/s/stderr")"
}
# The Nth request's variables, through a jq path.
req()    { jq -sc ".[$(( $1 - 1 ))].variables$2" "$tmp/s/requests.jsonl"; }
calls()  { cat "$tmp/s/calls"; }
sleeps() { tr '\n' ' ' < "$tmp/s/sleeps"; }
failed() { if [ "$rc" -ne 0 ]; then echo yes; else echo no; fi; }

echo "── the query asks for a page size, not a fixed 100"
q="$(bash "$SCRIPT" --query)"
has "the page size is a query variable" "$q" 'items(first:$first, after:$cursor)'
has "and the variable is declared" "$q" '$first:Int!'
has "the default owner is an organization" "$q" 'organization: organization(login:$org)'
has "a user-owned board is the same shape under the same alias" \
  "$(FRONT_DESK_OWNER_KIND=user bash "$SCRIPT" --query)" 'organization: user(login:$org)'
set +e; kerr="$(FRONT_DESK_OWNER_KIND=enterprise bash "$SCRIPT" --query 2>&1 >/dev/null)"; krc=$?; set -e
check "an unknown owner kind is refused" "$([ "$krc" -ne 0 ] && echo yes || echo no)" "yes"
has "and says what it accepts" "$kerr" "must be organization or user"

echo
echo "── a board that answers: smaller pages, read to the end"
scenario
page c1 true 1 2 > "$tmp/s/answer.1"
page c2 false 3  > "$tmp/s/answer.2"
run
check "exits 0" "$rc" "0"
check "every item on every page is projected" "$(jq -c '[.items[].number]' <<<"$out")" "[1,2,3]"
check "a page asks for 25 items, not 100" "$(req 1 .first)" "25"
check "the next page follows the cursor" "$(req 2 .cursor)" '"c1"'
check "no retry, so no pause" "$(sleeps)" ""

echo
echo "── a page GitHub cannot finish is asked again, smaller, from the same cursor"
scenario
page c1 true 1 2 > "$tmp/s/answer.1"
printf '%s\n' "$BUSY" > "$tmp/s/answer.2"
page c2 true 3   > "$tmp/s/answer.3"
page c3 false 4  > "$tmp/s/answer.4"
run
check "the run recovers and exits 0" "$rc" "0"
check "no item is lost or doubled by the retry" "$(jq -c '[.items[].number]' <<<"$out")" "[1,2,3,4]"
check "the retry asks from the SAME cursor" "$(req 3 .cursor)" '"c1"'
check "the retry asks for half the page" "$(req 3 .first)" "12"
check "the page after it is back to full size" "$(req 4 .first)" "25"
check "and follows the retried page's cursor" "$(req 4 .cursor)" '"c2"'
check "the retry pauses first" "$(sleeps)" "2 "
has "the retry is announced as a warning" "$err" "::warning title=Front Desk projection retrying::"
case "$err" in
  *'"c1"'*|*"page 2"*) bad "the retry warning names a cursor or page number (this log is public)" ;;
  *) ok "the retry warning names no cursor and no page number" ;;
esac

echo
echo "── retries run out: the run still FAILS, loudly"
scenario
printf '%s\n' "$BUSY" > "$tmp/s/answer.default"
run
check "a page GitHub never finishes fails the run" "$(failed)" "yes"
check "bounded: one try plus FRONT_DESK_RETRIES=4 retries" "$(calls)" "5"
check "each retry halves the page, down to one item" \
  "$(jq -sc 'map(.variables.first)' "$tmp/s/requests.jsonl")" "[25,12,6,3,1]"
check "the pauses double" "$(sleeps)" "2 4 8 16 "
has "the error is the one this lane has always raised" "$err" "::error title=Front Desk projection did NOT run::GraphQL answered without usable data"
has "it says how far the retries went" "$err" "after 4 retries, the last asking for 1 item(s)"
has "it says a one-item page failing points at an item" "$err" "points at an item on the board, not at page weight"
has "it carries GitHub's own words" "$err" "Something went wrong while executing your query"

echo
echo "── an error that is NOT GitHub failing to finish is never retried"
scenario
printf '%s\n' "$SCOPES" > "$tmp/s/answer.default"
run
check "a scope error fails the run" "$(failed)" "yes"
check "on the first answer" "$(calls)" "1"
check "with no pause" "$(sleeps)" ""
has "and with the original error" "$err" "GraphQL answered without usable data. First 200 chars:"

echo
echo "── the retry budget is per page, not per run"
scenario
page c1 true 1 > "$tmp/s/answer.1"
for n in 2 3 4 5; do printf '%s\n' "$BUSY" > "$tmp/s/answer.$n"; done
page c2 true 2 > "$tmp/s/answer.6"
for n in 7 8 9 10; do printf '%s\n' "$BUSY" > "$tmp/s/answer.$n"; done
page c3 false 3 > "$tmp/s/answer.11"
run
check "two hard pages in one run both recover" "$rc" "0"
check "and the board is whole" "$(jq -c '[.items[].number]' <<<"$out")" "[1,2,3]"

echo
echo "── the runaway cap is set in ITEMS, so smaller pages do not trip it early"
scenario
page c1 true 1 > "$tmp/s/answer.1"
page c2 true 2 > "$tmp/s/answer.2"
page c3 false 3 > "$tmp/s/answer.3"
# 20000 items / 10000 per page = a two-page cap, so the third page is refused.
run FRONT_DESK_PAGE_SIZE=10000
check "a board past 20k items fails" "$(failed)" "yes"
has "with the cap error, naming the derived cap" "$err" "FRONT_DESK_MAX_PAGES=2."

echo
echo "project.test.sh: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
