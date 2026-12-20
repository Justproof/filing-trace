# filing-trace

Find who is behind a company through public SEC EDGAR filings, from the command line.

**Not affiliated with or approved by the U.S. Securities and Exchange Commission.** The data comes from SEC EDGAR, the SEC's public filing system. Please cite the SEC as the source when you share what you find.

It was written for [How to search SEC filings for a company](https://pcdrama.com/blog/how-to-search-sec-filings-for-a-company), which walks through the same searches by hand.

## Status

Version 0.2.0 finds a company's CIK from its name and prints its name history. The ownership filings, the cover pages and the signer check come in the next releases.

## Install

```bash
git clone https://github.com/Justproof/filing-trace.git
cd filing-trace
chmod +x filing-trace.sh
```

It needs `curl`, `jq` and `xmllint`. macOS ships `curl` and `xmllint`, and recent versions ship `jq` too; if yours does not, `brew install jq`. On Debian or Ubuntu, `apt install curl jq libxml2-utils`.

## Run

```bash
./filing-trace.sh --ua "Your Name you@example.com" "AirNet Technology"
```

```
SEARCH      "AirNet Technology": 703 hits, CIK 0001413745 on 100 of the 100 read
CIK 0001413745
NAME        Yueda Digital Holding
TICKERS     YDKG
FORMER      AIRNET TECHNOLOGY INC.  from 2019-05-28 to 2025-09-18
FORMER      AIRMEDIA GROUP INC.  from 2007-10-19 to 2019-05-17
```

The name is searched as an exact phrase. The CIK printed is the filer most hits agree on; when two filers tie, the script lists both and stops, so pick one and run again with `--cik`. A name with no hits gets "EDGAR has nothing under this name", which is a normal answer for a private LLC: search the people behind it instead.

Add `--json` for one JSON object instead. `--help` lists every option.

## Using EDGAR fairly

The script follows the SEC's [fair access rules](https://www.sec.gov/os/accessing-edgar-data):

- **Your name and email go in the User-Agent.** The script refuses to run without `--ua` or `SEC_UA`, and it never sends a placeholder. The SEC's [privacy notice](https://www.sec.gov/privacy) says it records the IP address, time and software of each visit.
- **It stays well under 10 requests a second.** It pauses 0.15 seconds after each request and reads at most 25 filing documents a run (`--max` changes that).
- **It stops on a 403 or 429.** Either one means the SEC wants you to slow down.

The name search uses `efts.sec.gov`, the endpoint behind [EDGAR full-text search](https://www.sec.gov/edgar/search/). The SEC does not list it on its [API page](https://www.sec.gov/search-filings/edgar-application-programming-interfaces), so it can change without notice. If it stops answering, pass `--cik` instead.

## Tests

```bash
./test.sh
```

The tests run offline from saved responses in `tests/fixtures`. `tests/record.sh` saves a new one:

```bash
SEC_UA="Your Name you@example.com" tests/record.sh https://data.sec.gov/submissions/CIK0001413745.json
```

## License

MIT. See [LICENSE](LICENSE).
