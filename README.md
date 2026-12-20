# filing-trace

Find who is behind a company through public SEC EDGAR filings, from the command line.

**Not affiliated with or approved by the U.S. Securities and Exchange Commission.** The data comes from SEC EDGAR, the SEC's public filing system. Please cite the SEC as the source when you share what you find.

It was written for [How to search SEC filings for a company](https://pcdrama.com/blog/how-to-search-sec-filings-for-a-company), which walks through the same searches by hand.

## Status

Version 0.4.0 finds a company's CIK from its name, prints its name history, lists its ownership filings, and reads the people on their cover pages. Item 3 and the signer check come in the next releases.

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
FILINGS     59 ownership filings, newest first (1 only mention a former name)
  2026-07-01  3             0001213900-26-074037  https://www.sec.gov/Archives/edgar/data/1413745/...
  ...
  2022-04-07  SC 13D/A      0001104659-22-043384  https://www.sec.gov/Archives/edgar/data/1413745/...
  ...
COVERS      25 filings read, 33 more over the --max cap (raise it with --max)
  2026-04-16  3  0001425951-26-000003  https://www.sec.gov/Archives/edgar/data/1413745/...
    GUO MAN  |  address CALIFORNIA (CA)  |  director, officer (Chief Financial Officer)
  ...
  2022-04-07  SC 13D/A  0001104659-22-043384  https://www.sec.gov/Archives/edgar/data/1413745/...
    Unistar Group Holdings Limited  |  citizenship British Virgin Islands  |  CO  (from text, check the filing)
    Rui Du  |  citizenship People's Republic of China  |  IN  (from text, check the filing)
```

The name is searched as an exact phrase. The CIK printed is the filer most hits agree on; when two filers tie, the script lists both and stops, so pick one and run again with `--cik`. A name with no hits gets "EDGAR has nothing under this name", which is a normal answer for a private LLC: search the people behind it instead.

The filing list keeps the forms that make a person put a name on the record: Schedules 13D and 13G (the old `SC 13D` names and the structured `SCHEDULE 13D` names used since December 2024), Form D, and Forms 3 and 4. It comes from the company's filing list, plus one full-text search per former name inside the dates it was used. A filing marked `mentions` names the company under an old name but was filed about someone else; its link goes to that filer. `--all` also reads older pages of the filing list for companies with long histories.

Under `COVERS`, each person is listed in the order the filing gives them:

- **Schedules 13D and 13G** show each reporting person's citizenship or place of organization (row 6) and type (row 14). `IN` is an individual; `CO`, `OO` and the like are entities. When a holding company and a person report the same stake, the `IN` line is the person behind it.
- **Forms 3 and 4** show the insider, their relationship to the company, and their address, which is not a citizenship.
- **Form D** shows each related person, their relationships, and their address.

Structured filings (the `SCHEDULE 13D` and `13G` forms used since December 2024, Form D, Forms 3 and 4) are read field by field, and their country codes are turned into names from the SEC's code list in `data/country-codes.tsv`. Older 13Ds and 13Gs are HTML, so the script reads the text after each cover-page label and marks those lines `(from text, check the filing)`. Open the filing before you rely on one.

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

The tests run offline from saved responses in `tests/fixtures` (`INDEX.tsv` lists each one's URL; rows marked `synthetic` were written by hand to test an edge case). `tests/record.sh` saves a new one, and `EDGAR_RECORD=tests/fixtures` saves every response from a live run:

```bash
SEC_UA="Your Name you@example.com" tests/record.sh https://data.sec.gov/submissions/CIK0001413745.json
```

## License

MIT. See [LICENSE](LICENSE).
