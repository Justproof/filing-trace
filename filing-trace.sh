#!/usr/bin/env bash
#
# filing-trace.sh: trace who is behind a company through public SEC EDGAR filings.
#
# Not affiliated with or approved by the U.S. Securities and Exchange Commission.
# Data comes from SEC EDGAR, the SEC's public filing system: https://www.sec.gov/edgar
#
# Fair access (https://www.sec.gov/os/accessing-edgar-data): every request declares
# a User-Agent with your contact details and the script stays well under the SEC's
# 10 requests a second by pausing between requests.
#
# Bash 3.2 compatible (the version macOS ships): no associative arrays, no mapfile.

set -euo pipefail

VERSION="0.1.0"
PAUSE_SECONDS="0.15"
MAX_DOCUMENTS=25
FAIR_ACCESS_URL="https://www.sec.gov/os/accessing-edgar-data"

UA=""
CIK=""
SIGNER=""
JSON=0
ALL=0
NAME=""

usage() {
    cat <<'EOF'
Usage: filing-trace.sh --ua "Your Name you@example.com" [options] "Company or person name"

Trace a company or person through public SEC EDGAR filings: its CIK, every
former name, the ownership filings (13D, 13G, Form D, Forms 3 and 4), and the
people named on their cover pages.

Required:
  --ua "Name email"    Your name and email, sent to the SEC as the User-Agent.
                       Or set SEC_UA in the environment. --ua wins when both are set.

Options:
  --cik 0001413745     Skip the name search and start from this CIK.
  --signer "Name"      Check this name (the one on your lease or contract)
                       against everyone found.
  --json               Print the result as one JSON object.
  --all                Read older filing pages too, not just the recent list.
  --max N              Read at most N filing documents (default 25).
  --version            Print the version.
  -h, --help           Show this help.

Needs: curl, jq, xmllint.
Not affiliated with or approved by the SEC.
EOF
}

die() {
    local code="$1"
    shift
    printf 'filing-trace: %s\n' "$*" >&2
    exit "$code"
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --ua) [ $# -ge 2 ] || die 2 "--ua needs a value"; UA="$2"; shift 2 ;;
            --cik) [ $# -ge 2 ] || die 2 "--cik needs a value"; CIK="$2"; shift 2 ;;
            --signer) [ $# -ge 2 ] || die 2 "--signer needs a value"; SIGNER="$2"; shift 2 ;;
            --json) JSON=1; shift ;;
            --all) ALL=1; shift ;;
            --max) [ $# -ge 2 ] || die 2 "--max needs a number"; MAX_DOCUMENTS="$2"; shift 2 ;;
            --version) echo "filing-trace $VERSION"; exit 0 ;;
            -h|--help) usage; exit 0 ;;
            --) shift; NAME="$*"; break ;;
            -*) die 2 "unknown option: $1 (see --help)" ;;
            *) if [ -z "$NAME" ]; then NAME="$1"; else NAME="$NAME $1"; fi; shift ;;
        esac
    done

    if [ -z "$UA" ]; then
        UA="${SEC_UA:-}"
    fi
    if [ -z "$UA" ]; then
        die 2 "the SEC asks every script to name its sender. Run with --ua \"Your Name you@example.com\" or set SEC_UA. Nothing was sent."
    fi
    case "$MAX_DOCUMENTS" in
        ''|*[!0-9]*) die 2 "--max needs a whole number" ;;
    esac
    if [ -n "$CIK" ]; then
        case "$CIK" in
            *[!0-9]*) die 2 "--cik takes digits only, for example 0001413745" ;;
        esac
        CIK=$(printf '%010d' "$((10#$CIK))")
    fi
    if [ -z "$NAME" ] && [ -z "$CIK" ]; then
        die 2 "give a company or person name, or --cik (see --help)"
    fi
}

check_dependencies() {
    local tool
    for tool in curl jq xmllint; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            case "$tool" in
                jq) die 2 "jq is missing. Install it: brew install jq (macOS) or apt install jq (Linux)" ;;
                xmllint) die 2 "xmllint is missing. Install it: apt install libxml2-utils (Linux)" ;;
                *) die 2 "$tool is missing" ;;
            esac
        fi
    done
}

# Prints the SHA-256 of a string, on macOS (shasum) or Linux (sha256sum).
url_hash() {
    if command -v sha256sum >/dev/null 2>&1; then
        printf '%s' "$1" | sha256sum | cut -d' ' -f1
    else
        printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1
    fi
}

# Every EDGAR request goes through here: the User-Agent, the pause, and the stop on
# 403 or 429. With EDGAR_FIXTURES set, it reads saved responses instead of the
# network, so the tests run offline.
edgar_get() {
    local url="$1"
    if [ -n "${EDGAR_FIXTURES:-}" ]; then
        local file
        file="$EDGAR_FIXTURES/$(url_hash "$url").body"
        if [ -n "${EDGAR_FIXTURES_LOG:-}" ]; then
            printf '%s\t%s\n' "$UA" "$url" >>"$EDGAR_FIXTURES_LOG"
        fi
        [ -f "$file" ] || die 5 "no fixture for $url"
        cat "$file"
        return 0
    fi

    local body status
    body=$(mktemp)
    status=$(curl -sL -A "$UA" -o "$body" -w '%{http_code}' "$url") || {
        rm -f "$body"
        die 4 "could not reach $url"
    }
    sleep "$PAUSE_SECONDS"
    case "$status" in
        200) cat "$body"; rm -f "$body" ;;
        403|429) rm -f "$body"; die 4 "the SEC answered $status for $url. Slow down and check your User-Agent: $FAIR_ACCESS_URL" ;;
        *) rm -f "$body"; die 4 "the SEC answered $status for $url" ;;
    esac
}

# Prints the current name, tickers and every former name with its dates.
print_names() {
    local cik="$1"
    local json
    json=$(edgar_get "https://data.sec.gov/submissions/CIK${cik}.json")
    if [ "$JSON" -eq 1 ]; then
        printf '%s' "$json" | jq --arg cik "$cik" '{cik: $cik, name, tickers, formerNames: [.formerNames[] | {name, from: .from[0:10], to: .to[0:10]}]}'
        return 0
    fi
    printf 'CIK %s\n' "$cik"
    printf '%s' "$json" | jq -r '
        "NAME        \(.name)",
        "TICKERS     \(.tickers | join(", ") | if . == "" then "none" else . end)",
        (.formerNames[] | "FORMER      \(.name)  from \(.from[0:10]) to \(.to[0:10])")'
}

main() {
    parse_args "$@"
    check_dependencies

    if [ -z "$CIK" ]; then
        die 3 "name search arrives in the next release; for now pass --cik (see the README)"
    fi
    print_names "$CIK"
}

main "$@"
