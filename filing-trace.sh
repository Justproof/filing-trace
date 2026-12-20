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

VERSION="0.3.0"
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
# network, so the tests run offline. With EDGAR_RECORD set to a folder, a live run
# also saves each response there, under the same key, to become a fixture.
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
        200)
            if [ -n "${EDGAR_RECORD:-}" ]; then
                local key
                key=$(url_hash "$url")
                mkdir -p "$EDGAR_RECORD"
                cp "$body" "$EDGAR_RECORD/$key.body"
                printf '%s\t%s\n' "$key" "$url" >>"$EDGAR_RECORD/INDEX.tsv"
            fi
            cat "$body"
            rm -f "$body"
            ;;
        403|429) rm -f "$body"; die 4 "the SEC answered $status for $url. Slow down and check your User-Agent: $FAIR_ACCESS_URL" ;;
        *) rm -f "$body"; die 4 "the SEC answered $status for $url" ;;
    esac
}

# The forms that make a person put a name on the record: Schedules 13D and 13G (old
# HTML "SC" names and the structured names used since December 2024), Form D, and
# Forms 3 and 4.
OWNERSHIP_FORMS_RE='^(SC 13[DG]|SCHEDULE 13[DG])(/A)?$|^D(/A)?$|^[34]$'
OWNERSHIP_FORMS="SC 13D,SC 13D/A,SC 13G,SC 13G/A,SCHEDULE 13D,SCHEDULE 13D/A,SCHEDULE 13G,SCHEDULE 13G/A,D,D/A,3,4"

# Reads one submissions page (the "recent" block or an older page from files[], which
# share the same parallel arrays) and prints its ownership filings as a JSON array.
ownership_rows() {
    jq -c --arg re "$OWNERSHIP_FORMS_RE" '
        . as $r
        | [range(0; $r.form | length)
           | select($r.form[.] | test($re))
           | {date: $r.filingDate[.], form: $r.form[.], accession: $r.accessionNumber[.],
              document: $r.primaryDocument[.], source: "list", path_cik: null}]'
}

# Prints every ownership filing tied to the CIK as one JSON array, newest first:
# the filing list from the submissions record (older pages too with --all), plus
# filings that only mention a former name, found by one full-text search per
# former name inside the dates it was used.
list_filings() {
    local cik="$1" submissions="$2"
    local rows page_name page former forms_q fname from to query hits
    rows=$(printf '%s' "$submissions" | jq -c '.filings.recent' | ownership_rows)

    if [ "$ALL" -eq 1 ]; then
        for page_name in $(printf '%s' "$submissions" | jq -r '.filings.files[].name'); do
            page=$(edgar_get "https://data.sec.gov/submissions/${page_name}" | ownership_rows)
            rows=$(jq -cn --argjson a "$rows" --argjson b "$page" '$a + $b')
        done
    fi

    forms_q=$(jq -rn --arg f "$OWNERSHIP_FORMS" '$f | @uri')
    former=$(printf '%s' "$submissions" | jq -r '.formerNames[] | [.name, .from[0:10], .to[0:10]] | @tsv')
    while IFS="$(printf '\t')" read -r fname from to; do
        [ -n "$fname" ] || continue
        query=$(jq -rn --arg q "\"$fname\"" '$q | @uri')
        hits=$(edgar_get "https://efts.sec.gov/LATEST/search-index?q=${query}&forms=${forms_q}&dateRange=custom&startdt=${from}&enddt=${to}" \
            | jq -c --arg cik "$cik" --arg name "$fname" '
                [.hits.hits[]._source
                 | {date: .file_date, form, accession: .adsh, document: null,
                    source: (if (.ciks | index($cik)) then "list" else "mention" end),
                    path_cik: (if (.ciks | index($cik)) then $cik else .ciks[0] end),
                    mentions: $name}]')
        rows=$(jq -cn --argjson a "$rows" --argjson b "$hits" '$a + $b')
    done <<EOF
$former
EOF

    printf '%s' "$rows" | jq -c --arg cik "$((10#$cik))" '
        group_by(.accession)
        | map(sort_by(.source == "mention") | .[0])
        | map(. + {index: "https://www.sec.gov/Archives/edgar/data/\((.path_cik // $cik) | tonumber)/\(.accession | gsub("-"; ""))/\(.accession)-index.html"})
        | sort_by(.date) | reverse'
}

print_names() {
    printf '%s' "$1" | jq -r '
        "NAME        \(.name)",
        "TICKERS     \(.tickers | join(", ") | if . == "" then "none" else . end)",
        (.formerNames[] | "FORMER      \(.name)  from \(.from[0:10]) to \(.to[0:10])")'
}

print_filings() {
    printf '%s' "$1" | jq -r '
        "FILINGS     \(length) ownership filings, newest first"
        + (map(select(.source == "mention")) | length | if . > 0 then " (\(.) only mention a former name)" else "" end),
        (.[] | "  \(.date)  \(.form | . + (" " * (14 - length)))\(.accession)  \(.index)"
               + (if .source == "mention" then "  mentions \(.mentions)" else "" end))'
}

# Searches EDGAR full-text search for the exact name and sets CIK to the filer the
# hits agree on: the most frequent first CIK across the hits read. A tie stops the
# run (exit 3), because guessing would trace the wrong company.
find_cik() {
    local query json total read counts top second
    query=$(jq -rn --arg q "\"$NAME\"" '$q | @uri')
    json=$(edgar_get "https://efts.sec.gov/LATEST/search-index?q=${query}")
    total=$(printf '%s' "$json" | jq -r '.hits.total.value // 0')

    if [ "$total" -eq 0 ]; then
        if [ "$JSON" -eq 1 ]; then
            jq -n --arg name "$NAME" '{query: $name, hits: 0, cik: null}'
        else
            printf 'SEARCH      "%s": 0 hits\n' "$NAME"
            printf 'EDGAR has nothing under this name. Search the people behind it instead: its officers, members and the listed companies they bought into.\n'
        fi
        exit 0
    fi

    read=$(printf '%s' "$json" | jq -r '.hits.hits | length')
    counts=$(printf '%s' "$json" | jq -r '
        [.hits.hits[]._source.ciks[0] // empty]
        | group_by(.) | map({cik: .[0], n: length}) | sort_by(-.n)
        | .[] | "\(.cik) \(.n)"')
    top=$(printf '%s\n' "$counts" | sed -n 1p)
    second=$(printf '%s\n' "$counts" | sed -n 2p)

    if [ -n "$second" ] && [ "${top#* }" = "${second#* }" ]; then
        printf 'SEARCH      "%s": %s hits, no single filer leads\n' "$NAME" "$total" >&2
        printf '%s\n' "$counts" | awk -v n="${top#* }" '$2 == n { printf "TIED        CIK %s on %s of the hits read\n", $1, $2 }' >&2
        die 3 "pick one and run again with --cik"
    fi

    CIK="${top% *}"
    SEARCH_TOTAL="$total"
    SEARCH_READ="$read"
    SEARCH_LEAD="${top#* }"
}

SEARCH_TOTAL=""
SEARCH_READ=""
SEARCH_LEAD=""

main() {
    parse_args "$@"
    check_dependencies

    if [ -z "$CIK" ]; then
        find_cik
        if [ "$JSON" -eq 0 ]; then
            printf 'SEARCH      "%s": %s hits, CIK %s on %s of the %s read\n' \
                "$NAME" "$SEARCH_TOTAL" "$CIK" "$SEARCH_LEAD" "$SEARCH_READ"
        fi
    fi

    local submissions filings
    submissions=$(edgar_get "https://data.sec.gov/submissions/CIK${CIK}.json")
    filings=$(list_filings "$CIK" "$submissions")

    if [ "$JSON" -eq 1 ]; then
        printf '%s' "$submissions" | jq --arg cik "$CIK" --arg query "$NAME" --arg hits "$SEARCH_TOTAL" --argjson filings "$filings" '
            {query: (if $query == "" then null else $query end),
             hits: (if $hits == "" then null else ($hits | tonumber) end),
             cik: $cik, name, tickers,
             formerNames: [.formerNames[] | {name, from: .from[0:10], to: .to[0:10]}],
             filings: $filings}'
        return 0
    fi

    printf 'CIK %s\n' "$CIK"
    print_names "$submissions"
    print_filings "$filings"
}

main "$@"
