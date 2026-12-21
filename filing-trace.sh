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

VERSION="1.0.1"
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
    local url="$1" fixture_status
    if [ -n "${EDGAR_FIXTURES:-}" ]; then
        local file
        file="$EDGAR_FIXTURES/$(url_hash "$url").body"
        if [ -n "${EDGAR_FIXTURES_LOG:-}" ]; then
            printf '%s\t%s\n' "$UA" "$url" >>"$EDGAR_FIXTURES_LOG"
        fi
        if [ -f "${file%.body}.status" ]; then
            fixture_status=$(cat "${file%.body}.status")
            case "$fixture_status" in
                403|429) die 4 "the SEC answered $fixture_status for $url. Slow down and check your User-Agent: $FAIR_ACCESS_URL" ;;
                *) die 4 "the SEC answered $fixture_status for $url" ;;
            esac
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

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
COUNTRY_CODES="$SCRIPT_DIR/data/country-codes.tsv"

# Turns an EDGAR state or country code into its name, keeping the code: "Z4" prints
# "CANADA (Federal Level) (Z4)". An unknown code prints as itself.
country_name() {
    local code="$1" name=""
    [ -n "$code" ] || return 0
    if [ -f "$COUNTRY_CODES" ]; then
        name=$(awk -F'\t' -v c="$code" '$1 == c { print $2; exit }' "$COUNTRY_CODES")
    fi
    if [ -n "$name" ]; then printf '%s (%s)' "$name" "$code"; else printf '%s' "$code"; fi
}

# Each parser reads one saved document and prints one line per person:
# name<TAB>place<TAB>type or relationship<TAB>source ("xml" or "text")<TAB>what the place is
# ("citizenship" on a 13D or 13G cover page, "address" on Forms 3, 4 and D).

xml_value() {
    xmllint --xpath "string($2)" "$1" 2>/dev/null || true
}

# XML flags are "1" in some filings and "true" in others.
is_set() {
    case "$1" in 1|true|TRUE|True) return 0 ;; *) return 1 ;; esac
}

parse_schedule_xml() {
    local file="$1" count i base code
    count=$(xml_value "$file" "count(//*[local-name()='reportingPersonInfo'])")
    i=1
    while [ "$i" -le "${count:-0}" ]; do
        base="(//*[local-name()='reportingPersonInfo'])[$i]"
        code=$(xml_value "$file" "$base/*[local-name()='citizenshipOrOrganization']")
        printf '%s\t%s\t%s\txml' \
            "$(xml_value "$file" "$base/*[local-name()='reportingPersonName']")" \
            "$(country_name "$code")" \
            "$(xml_value "$file" "$base/*[local-name()='typeOfReportingPerson']")"
        printf '\tcitizenship\n'
        i=$((i + 1))
    done
}

parse_ownership_xml() {
    local file="$1" count i base country roles title other
    count=$(xml_value "$file" "count(//*[local-name()='reportingOwner'])")
    i=1
    while [ "$i" -le "${count:-0}" ]; do
        base="(//*[local-name()='reportingOwner'])[$i]"
        country=$(xml_value "$file" "$base//*[local-name()='rptOwnerStateDescription']")
        if [ -z "$country" ]; then
            country=$(country_name "$(xml_value "$file" "$base//*[local-name()='rptOwnerState']")")
        fi
        roles=""
        is_set "$(xml_value "$file" "$base//*[local-name()='isDirector']")" && roles="${roles}director, "
        if is_set "$(xml_value "$file" "$base//*[local-name()='isOfficer']")"; then
            title=$(xml_value "$file" "$base//*[local-name()='officerTitle']")
            roles="${roles}officer${title:+ ($title)}, "
        fi
        is_set "$(xml_value "$file" "$base//*[local-name()='isTenPercentOwner']")" && roles="${roles}10% owner, "
        if is_set "$(xml_value "$file" "$base//*[local-name()='isOther']")"; then
            other=$(xml_value "$file" "$base//*[local-name()='otherText']")
            roles="${roles}${other:-other}, "
        fi
        printf '%s\t%s\t%s\txml\taddress\n' \
            "$(xml_value "$file" "$base//*[local-name()='rptOwnerName']")" \
            "$country" "${roles%, }"
        i=$((i + 1))
    done
}

parse_form_d_xml() {
    local file="$1" count i base first last name relations
    count=$(xml_value "$file" "count(//*[local-name()='relatedPersonInfo'])")
    i=1
    while [ "$i" -le "${count:-0}" ]; do
        base="(//*[local-name()='relatedPersonInfo'])[$i]"
        first=$(xml_value "$file" "$base//*[local-name()='firstName']")
        last=$(xml_value "$file" "$base//*[local-name()='lastName']")
        case "$first" in N/A|n/a|NA) first="" ;; esac
        name="${first:+$first }$last"
        relations=$(xmllint --xpath "$base//*[local-name()='relationship']/text()" "$file" 2>/dev/null | paste -sd ',' - | sed 's/,/, /g')
        printf '%s\t%s\t%s\txml\taddress\n' "$name" \
            "$(country_name "$(xml_value "$file" "$base//*[local-name()='stateOrCountry']")")" \
            "$relations"
        i=$((i + 1))
    done
}

# Old HTML and text 13Ds and 13Gs: strip the tags, then read the text after each
# cover-page label up to the next row's label. These values are marked "text".
html_text() {
    local file="$1" nbsp rsquo
    nbsp=$(printf '\302\240')
    rsquo=$(printf '\342\200\231')
    sed -e 's/<[^>]*>/ /g' \
        -e 's/&nbsp;/ /g; s/&#160;/ /g; s/&#xa0;/ /g; s/&#xA0;/ /g' \
        -e "s/&#8217;/'/g; s/&rsquo;/'/g; s/&#146;/'/g; s/$rsquo/'/g" \
        -e 's/&ldquo;/"/g; s/&rdquo;/"/g; s/&#8220;/"/g; s/&#8221;/"/g; s/&quot;/"/g; s/&#34;/"/g' \
        -e 's/&mdash;/-/g; s/&ndash;/-/g; s/&#8212;/-/g; s/&#8211;/-/g; s/&lt;/</g; s/&gt;/>/g' \
        -e 's/&amp;/\&/g; s/&#38;/\&/g' \
        -e "s/$nbsp/ /g" "$file" \
    | tr '\r\n\t' '   ' | tr -s ' '
    echo
}

parse_schedule_html() {
    html_text "$1" | awk '
        function clean(v) {
            gsub(/^[ .:;,0-9]+/, "", v)
            gsub(/[ .:;,(]+$/, "", v)
            gsub(/ [0-9]+$/, "", v)
            gsub(/ *\([0-9]+\)$/, "", v)
            gsub(/ +[0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9][0-9]$/, "", v)
            gsub(/^ +| +$/, "", v)
            return v
        }
        function cut(text, low, from, label,   at) {
            at = index(substr(low, from), label)
            return at ? from + at - 1 : 0
        }
        {
            text = $0
            low = tolower(text)
            pos = 1
            while (match(substr(low, pos), /names? of reporting persons?/)) {
                start = pos + RSTART - 1 + RLENGTH
                stop = cut(text, low, start, "check the appropriate box")
                if (!stop) break
                name = substr(text, start, stop - start)
                lname = tolower(name)
                at = index(lname, "(entities only)")
                # Most covers print the name after the I.R.S. label; some (a 2010
                # 13G by Sloane Robinson LLP) print it before.
                if (at) {
                    after = substr(name, at + 15)
                    if (clean(after) ~ /[A-Za-z][A-Za-z]/) {
                        name = after
                    } else {
                        name = substr(name, 1, at - 1)
                        if (match(tolower(name), /i\.? ?r\.? ?s\.? +identification/)) name = substr(name, 1, RSTART - 1)
                    }
                }
                cstart = cut(text, low, stop, "citizenship or place of organization")
                if (!cstart) break
                cstart += length("citizenship or place of organization")
                cstop = cut(text, low, cstart, "number of shares")
                if (!cstop) cstop = cstart + 80
                country = substr(text, cstart, cstop - cstart)
                tstart = cut(text, low, cstop, "type of reporting person")
                if (!tstart) break
                rest = substr(text, tstart + 24, 60)
                gsub(/\([^)]*\)/, " ", rest)
                kind = ""
                if (match(rest, /[A-Z][A-Z]/)) kind = substr(rest, RSTART, RLENGTH)
                printf "%s\t%s\t%s\ttext\tcitizenship\n", clean(name), clean(country), kind
                pos = tstart + 24
            }
        }'
}

# Item 3, "Source and Amount of Funds or Other Consideration": who paid and with
# what. Structured filings carry it in a field; older ones are read from the text
# after the last cover page, up to Item 4. Trimmed to 400 characters.
item3_text() {
    local file="$1" form="$2" text=""
    case "$form" in
        "SCHEDULE 13D"*) text=$(xml_value "$file" "//*[local-name()='fundsSource']") ;;
        "SC 13D"*)
            text=$(html_text "$file" | awk '
                {
                    low = tolower($0)
                    last = 0; pos = 1
                    while ((at = index(substr(low, pos), "type of reporting person")) > 0) { last = pos + at - 1; pos = last + 1 }
                    rest = substr(low, last + 1)
                    if (!match(rest, /item 3[.: ]/)) exit
                    start = last + RSTART + RLENGTH
                    tail = substr(low, start)
                    stop = index(tail, "item 4")
                    if (!stop) stop = 800
                    print substr($0, start, stop - 1)
                }') ;;
    esac
    text=$(printf '%s' "$text" | tr -s ' \n\t' '   ' | sed -E -e 's/^[ .:]*//' -e 's/ *$//' -e 's/" ([^"]{1,80}) "/"\1"/g')
    case "$text" in
        [Ss]ource\ and\ [Aa]mount*) text=$(printf '%s' "$text" | sed -E 's/^[Ss]ource and [Aa]mount of [Ff]unds( or [Oo]ther [Cc]onsideration)?[ .:]*//') ;;
    esac
    if [ "${#text}" -gt 400 ]; then
        text="$(printf '%s' "$text" | cut -c1-397)..."
    fi
    printf '%s' "$text"
}

# Reads the cover pages of up to MAX_DOCUMENTS filings from the list (never the
# filings that only mention a former name) and prints them as one JSON object keyed
# by accession number, plus the count of filings left unread over the cap.
read_cover_pages() {
    local cik="$1" filings="$2"
    local result='{}' docs_read=0 unread=0 row form accession document url tmp lines persons funds
    while IFS="$(printf '\t')" read -r form accession document; do
        [ -n "$accession" ] || continue
        if [ "$docs_read" -ge "$MAX_DOCUMENTS" ]; then
            unread=$((unread + 1))
            continue
        fi
        document="${document#xsl*/}"
        [ -n "$document" ] && [ "$document" != "null" ] || continue
        url="https://www.sec.gov/Archives/edgar/data/$((10#$cik))/$(printf '%s' "$accession" | tr -d '-')/${document}"
        tmp=$(mktemp)
        edgar_get "$url" >"$tmp"
        docs_read=$((docs_read + 1))
        case "$form" in
            "SCHEDULE 13D"*|"SCHEDULE 13G"*) lines=$(parse_schedule_xml "$tmp") ;;
            D|D/A) lines=$(parse_form_d_xml "$tmp") ;;
            3|4) lines=$(parse_ownership_xml "$tmp") ;;
            *) lines=$(parse_schedule_html "$tmp") ;;
        esac
        funds=$(item3_text "$tmp" "$form")
        rm -f "$tmp"
        persons=$(printf '%s\n' "$lines" | jq -Rnc --arg url "$url" --arg item3 "$funds" '
            [inputs | select(length > 0) | split("\t")
             | {name: .[0], place: .[1], place_is: .[4], type: .[2], from_text: (.[3] == "text")}]
            | reduce .[] as $p ([]; if any(.[]; . == $p) then . else . + [$p] end)
            | {document: $url, persons: ., item3: (if $item3 == "" then null else $item3 end)}' 2>/dev/null \
            || printf '{"document":"%s","persons":[]}' "$url")
        result=$(jq -cn --argjson r "$result" --arg a "$accession" --argjson p "$persons" '$r + {($a): $p}')
    done <<EOF
$(printf '%s' "$filings" | jq -r '.[] | select(.source == "list") | [.form, .accession, (.document // "null")] | @tsv')
EOF
    jq -cn --argjson pages "$result" --argjson unread "$unread" '{pages: $pages, unread: $unread}'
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

# Builds the whole result as one JSON object: names, filings with their cover pages
# and Item 3, the names to search next, the signer check and the questions to ask.
build_report() {
    local submissions="$1" filings="$2" covers="$3"
    printf '%s' "$submissions" | jq \
        --arg cik "$CIK" --arg query "$NAME" --arg hits "$SEARCH_TOTAL" --arg signer "$SIGNER" \
        --argjson filings "$filings" --argjson covers "$covers" '
        def norm: ascii_downcase | gsub("[^a-z0-9 ]"; " ")
            | gsub("\\b(ltd|limited|inc|incorporated|llc|corp|corporation)\\b"; " ")
            | gsub(" +"; " ") | ltrimstr(" ") | rtrimstr(" ");
        def tokens: norm | split(" ") | sort;
        def same($a; $b): ($a | norm) == ($b | norm) or (($a | tokens) == ($b | tokens));

        ([.name] + [.formerNames[].name]) as $company
        | [$filings[] | . + ($covers.pages[.accession] // {})] as $all
        | ([$all[] | select(.persons) | . as $f | .persons[] | . + {date: $f.date, form: $f.form, accession: $f.accession, document: $f.document}]) as $people
        | ($people
           | reduce .[] as $p ([]; if any(.[]; same(.name; $p.name)) then . else . + [$p] end)
           | map(select(.name as $n | all($company[]; same(.; $n) | not)))
           | map({name, type, place, place_is,
                  command: "filing-trace.sh \"\(.name)\""})) as $next
        | (if $signer == "" then null else
            {name: $signer,
             matches: ([($company[] | select(same(.; $signer)) | {name: ., where: "the company itself (current or former name)"})]
                       + [$people[] | select(same(.name; $signer))
                          | {name, where: "\(.date) \(.form) \(.accession)", document}])}
           end) as $signer_check
        | ([$people[] | select(.type == "IN") | .name | select($signer == "" or (same(.; $signer) | not))] | unique | .[0:5]) as $individuals
        | {query: (if $query == "" then null else $query end),
           hits: (if $hits == "" then null else ($hits | tonumber) end),
           cik: $cik, name, tickers,
           formerNames: [.formerNames[] | {name, from: .from[0:10], to: .to[0:10]}],
           filings: $all,
           unread: $covers.unread,
           search_next: $next,
           signer: $signer_check,
           questions: [
             "Who owns or controls \(if $signer == "" then "the company that signs" else $signer end)? For a company, ask for its members or shareholders; for a person, ask whom they sign for.",
             (if ($individuals | length) > 0
              then "How is the signer related to \($individuals | join(", "))? Each is named as an individual (type IN) on a cover page."
              else "How is the signer related to the people and companies named in these filings?" end),
             "Where did the money in Item 3 come from, and does any of it pass to or from the signer?"
           ]}'
}

print_report() {
    printf '%s' "$1" | jq -r '
        "CIK \(.cik)",
        "NAME        \(.name)",
        "TICKERS     \(.tickers | join(", ") | if . == "" then "none" else . end)",
        (.formerNames[] | "FORMER      \(.name)  from \(.from) to \(.to)"),
        "FILINGS     \(.filings | length) ownership filings, newest first"
          + (.filings | map(select(.source == "mention")) | length | if . > 0 then " (\(.) only mention a former name)" else "" end),
        (.filings[] | "  \(.date)  \(.form | . + (" " * (14 - length)))\(.accession)  \(.index)"
                      + (if .source == "mention" then "  mentions \(.mentions)" else "" end)),
        ([.filings[] | select(.persons)]) as $read
        | "COVERS      \($read | length) filings read" + (if .unread > 0 then ", \(.unread) more over the --max cap (raise it with --max)" else "" end),
          ($read[] | "  \(.date)  \(.form)  \(.accession)  \(.document)",
             (if (.persons | length) == 0 then "    (no names found; open the filing)"
              else (.persons[] | "    \(.name)  |  \(.place_is) \(if .place == "" then "?" else .place end)  |  \(if .type == "" then "?" else .type end)"
                                  + (if .from_text then "  (from text, check the filing)" else "" end)) end),
             (if .item3 then "    ITEM 3  \(.item3)" else empty end)),
        "SEARCH NEXT \(.search_next | length) names from the cover pages, one search each:",
        (.search_next[] | "  \(.command)" + (if .type and .type != "" then "    # \(.type)" else "" end)),
        (if .signer then
            "SIGNER      \(.signer.name)",
            (if (.signer.matches | length) == 0 then "  not in these filings"
             else (.signer.matches[] | "  found on: \(.where)" + (if .document then "  \(.document)" else "" end)) end)
         else empty end),
        "ASK IN WRITING BEFORE YOU SIGN",
        (.questions | to_entries[] | "  \(.key + 1). \(.value)"),
        "",
        "Data from SEC EDGAR, the SEC'"'"'s public filing system. Not affiliated with or approved by the SEC."'
}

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

    local submissions filings covers report
    submissions=$(edgar_get "https://data.sec.gov/submissions/CIK${CIK}.json")
    filings=$(list_filings "$CIK" "$submissions")
    covers=$(read_cover_pages "$CIK" "$filings")
    report=$(build_report "$submissions" "$filings" "$covers")

    if [ "$JSON" -eq 1 ]; then
        printf '%s\n' "$report"
    else
        print_report "$report"
    fi
}

main "$@"
