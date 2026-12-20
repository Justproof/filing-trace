#!/usr/bin/env bash
#
# Offline tests for filing-trace.sh. Every request is served from tests/fixtures,
# so nothing here touches the network.

set -uo pipefail

cd "$(dirname "$0")"
SCRIPT=./filing-trace.sh
export EDGAR_FIXTURES="$PWD/tests/fixtures"
LOG=$(mktemp)
export EDGAR_FIXTURES_LOG="$LOG"
PASS=0
FAIL=0

check() {
    local name="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        PASS=$((PASS + 1))
        printf 'ok    %s\n' "$name"
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL  %s\n      expected: %s\n      actual:   %s\n' "$name" "$expected" "$actual"
    fi
}

contains() {
    local name="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) check "$name" yes yes ;;
        *) check "$name" "contains: $needle" "$haystack" ;;
    esac
}

# US-001: no User-Agent, no run, no request.
: >"$LOG"
out=$(env -u SEC_UA "$SCRIPT" --cik 1413745 2>&1)
check "no User-Agent exits 2" 2 "$?"
contains "no User-Agent explains how to set one" "--ua" "$out"
check "no User-Agent sends nothing" 0 "$(wc -l <"$LOG" | tr -d ' ')"

# US-001: --ua beats SEC_UA.
: >"$LOG"
SEC_UA="Env Sender env@example.com" "$SCRIPT" --ua "Flag Sender flag@example.com" --cik 1413745 >/dev/null 2>&1
check "--ua wins over SEC_UA" "Flag Sender flag@example.com" "$(cut -f1 "$LOG" | head -1)"

# US-001: SEC_UA alone is enough.
: >"$LOG"
SEC_UA="Env Sender env@example.com" "$SCRIPT" --cik 1413745 >/dev/null 2>&1
check "SEC_UA is used when --ua is absent" "Env Sender env@example.com" "$(cut -f1 "$LOG" | head -1)"

# --cik is padded to 10 digits.
check "--cik is padded" "https://data.sec.gov/submissions/CIK0001413745.json" "$(cut -f2 "$LOG" | head -1)"

# US-003: name history for AirNet.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745)
contains "current name" "NAME        Yueda Digital Holding" "$out"
contains "AirNet dates" "FORMER      AIRNET TECHNOLOGY INC.  from 2019-05-28 to 2025-09-18" "$out"
contains "AirMedia dates" "FORMER      AIRMEDIA GROUP INC.  from 2007-10-19 to 2019-05-17" "$out"

# US-010 (partial): --json is valid JSON with the CIK.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745 --json)
check "--json carries the CIK" "0001413745" "$(printf '%s' "$out" | jq -r .cik)"

# Bad input.
"$SCRIPT" --ua "Test test@example.com" --cik 14x >/dev/null 2>&1
check "non-digit CIK exits 2" 2 "$?"
"$SCRIPT" --ua "Test test@example.com" --max lots --cik 1 >/dev/null 2>&1
check "non-number --max exits 2" 2 "$?"

rm -f "$LOG"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
