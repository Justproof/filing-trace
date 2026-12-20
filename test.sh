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

# US-002: a name resolves to the CIK most hits agree on.
: >"$LOG"
out=$("$SCRIPT" --ua "Test test@example.com" "AirNet Technology")
contains "name search finds AirNet's CIK" "CIK 0001413745 on 100 of the 100 read" "$out"
contains "name search then prints the history" "NAME        Yueda Digital Holding" "$out"
check "the name is quoted and encoded" "https://efts.sec.gov/LATEST/search-index?q=%22AirNet%20Technology%22" "$(cut -f2 "$LOG" | head -1)"

# US-002: --json carries the query and hit count.
out=$("$SCRIPT" --ua "Test test@example.com" --json "AirNet Technology")
check "--json carries the query" "AirNet Technology 703" "$(printf '%s' "$out" | jq -r '"\(.query) \(.hits)"')"

# US-002: zero hits says so and exits 0.
out=$("$SCRIPT" --ua "Test test@example.com" "Mars Data Tech")
check "zero hits exits 0" 0 "$?"
contains "zero hits says EDGAR has nothing" "EDGAR has nothing under this name" "$out"

# US-002: a tie stops the run.
out=$("$SCRIPT" --ua "Test test@example.com" "Tie Example" 2>&1)
check "a tie exits 3" 3 "$?"
contains "a tie lists the first CIK" "TIED        CIK 0000000001" "$out"
contains "a tie lists the second CIK" "TIED        CIK 0000000002" "$out"

# US-004: the ownership filings, newest first.
: >"$LOG"
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745)
contains "filing count" "FILINGS     59 ownership filings, newest first (1 only mention a former name)" "$out"
contains "Unistar 13D/A listed" "2022-04-07  SC 13D/A      0001104659-22-043384  https://www.sec.gov/Archives/edgar/data/1413745/000110465922043384/0001104659-22-043384-index.html" "$out"
contains "Northern Shore 13D/A listed" "2022-04-07  SC 13D/A      0001104659-22-043388" "$out"
check "newest first" "2026-07-01" "$(printf '%s\n' "$out" | grep -m1 -E '^  [0-9]{4}-' | awk '{print $1}')"
contains "a mention links under its filer" "data/1353970/000121390019006394/0001213900-19-006394-index.html  mentions AIRMEDIA GROUP INC." "$out"
contains "a former name is searched inside its dates" "q=%22AIRNET%20TECHNOLOGY%20INC.%22&forms=" "$(cut -f2 "$LOG")"
contains "the search carries the start date" "startdt=2019-05-28&enddt=2025-09-18" "$(cut -f2 "$LOG")"
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745 --json)
check "--json carries 59 filings" 59 "$(printf '%s' "$out" | jq '.filings | length')"

# US-004: older pages are read only with --all.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 9)
contains "without --all, the recent list only" "FILINGS     1 ownership filings" "$out"
out=$("$SCRIPT" --ua "Test test@example.com" --cik 9 --all)
contains "with --all, older pages too" "FILINGS     2 ownership filings" "$out"
contains "the older Form D is listed" "2010-05-05  D             0000000009-10-000001" "$out"
contains "the I.R.S. line is skipped" "    Example Holdings Ltd.  |  citizenship Cayman Islands  |  CO  (from text, check the filing)" "$out"
contains "Form D lists every relationship" "    Jane Example  |  address TEXAS (TX)  |  Executive Officer, Director" "$out"

# US-006: old HTML cover pages, in cover-page order, marked as read from text.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745)
contains "the cap is reported" "COVERS      25 filings read, 33 more over the --max cap (raise it with --max)" "$out"
contains "Unistar's first cover page" "    Unistar Group Holdings Limited  |  citizenship British Virgin Islands  |  CO  (from text, check the filing)
    Rui Du  |  citizenship People's Republic of China  |  IN  (from text, check the filing)" "$out"
contains "Northern Shore's two cover pages" "    Northern Shore Group Limited  |  citizenship British Virgin Islands  |  CO  (from text, check the filing)
    Zhichao Li  |  citizenship People's Republic of China  |  IN  (from text, check the filing)" "$out"
case "$out" in *"Zhichao Li (2)"*) check "footnote marks are stripped" "no (2)" "found (2)" ;; *) check "footnote marks are stripped" yes yes ;; esac

# US-005: Forms 3 and 4, with the relationship and the address.
contains "a Form 3 officer" "    GUO MAN  |  address CALIFORNIA (CA)  |  director, officer (Chief Financial Officer)" "$out"
contains "a Form 3 foreign address" "    Hon Siong Lin  |  address MALAYSIA  |  director" "$out"

# US-005: a structured 13D, with the country code turned into its name.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 8)
contains "structured 13D person" "    Canada Pension Plan Investment Board  |  citizenship CANADA (Federal Level) (Z4)  |  CO" "$out"
contains "structured 13D second person" "    CPP Investment Board PMI-2 Inc.  |  citizenship CANADA (Federal Level) (Z4)  |  CO" "$out"
case "$out" in *"from text"*) check "structured values are not marked as text" no yes ;; *) check "structured values are not marked as text" yes yes ;; esac

# US-005: Form D related persons.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 7)
contains "Form D related person" "    Inland Private Capital Corporation  |  address ILLINOIS (IL)  |  Executive Officer" "$out"

# US-009 (partial): --max lowers the cap.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745 --max 2)
contains "--max 2 reads two" "COVERS      2 filings read, 56 more over the --max cap" "$out"

# --json carries the persons in order.
out=$("$SCRIPT" --ua "Test test@example.com" --cik 0001413745 --json)
check "--json persons in cover-page order" "Unistar Group Holdings Limited,Rui Du" "$(printf '%s' "$out" | jq -r '.filings[] | select(.accession == "0001104659-22-043384") | [.persons[].name] | join(",")')"
check "--json unread count" 33 "$(printf '%s' "$out" | jq '.unread')"

# Bad input.
"$SCRIPT" --ua "Test test@example.com" --cik 14x >/dev/null 2>&1
check "non-digit CIK exits 2" 2 "$?"
"$SCRIPT" --ua "Test test@example.com" --max lots --cik 1 >/dev/null 2>&1
check "non-number --max exits 2" 2 "$?"

rm -f "$LOG"
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
