# find-mirror-ubuntu

Find Ubuntu mirrors that actually serve **your architecture and release**, and rank them by **download speed** and **how up to date they are**.

Launchpad lists hundreds of Ubuntu mirrors, but many of them don't carry `ubuntu-ports` (arm64, riscv64, ...), lag behind the primary archive, or are simply slow from where you are. This script checks them all from your own network and tells you which ones are worth putting in your apt sources.

```console
$ ./find-mirror-ubuntu.bash riscv64 noble main 2>/dev/null | rank
Idx  URL                                                     Speed(MiB/s)  Delay(sec)
1    http://ftp.yz.yamagata-u.ac.jp/pub/linux/ubuntu/ports/  6.9           0
5    http://ports.ubuntu.com/                                1.7           0
6    http://ports.ubuntu.com/ubuntu-ports/                   1.7           0
2    http://mirror.aarnet.edu.au/ubuntu-ports/               2.8           49168
7    https://mirror.aarnet.edu.au/ubuntu-ports/              2.6           49168
3    http://mirror.solnode.io/ubuntu-ports/                  0.0           NA
4    http://mirror.solnode.io/ubuntu/releases/               0.0           NA
```

(`rank` is a small helper for sorting the output. See [Rank the results](#rank-the-results).)

## Contents

- [Quick start](#quick-start)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Usage](#usage)
- [Reading the output](#reading-the-output)
- [Recipes](#recipes)
- [Good to know](#good-to-know)
- [Troubleshooting](#troubleshooting)
- [License](#license)

## Quick start

```console
$ git clone <this repository> && cd find-mirror-ubuntu
$ RESTRICT=40 ./find-mirror-ubuntu.bash arm64 noble main   # quick trial: first 40 mirrors only
$ ./find-mirror-ubuntu.bash arm64 noble main > result.txt  # full run: all mirrors (takes a while)
```

Progress goes to stderr, and the result table goes to stdout, so `> result.txt` saves only the table.

## How it works

1. **Reference timestamp.** Reads the `Last-Modified` time of the `Release` file on the primary site:
   `http://archive.ubuntu.com/ubuntu/` for `amd64`/`i386`, and `http://ports.ubuntu.com/` for everything else.
   If that file doesn't exist, the ARCH / CODE NAME / REPO TYPE combination is rejected.
2. **Mirror discovery.** Collects every http(s) mirror listed on [launchpad.net/ubuntu/+archivemirrors](https://launchpad.net/ubuntu/+archivemirrors), plus the primary site.
3. **Existence check (concurrent).** For each mirror, checks that `dists/<CODE NAME>/<REPO TYPE>/binary-<ARCH>/` exists.
   The `ubuntu-ports/` directory on the same host is tried too, because many hosts serve ports there.
4. **Speed and delay test (sequential by default).** For each mirror that passed:
   - downloads the first 5MiB of `dists/<CODE NAME>/Contents-<ARCH>.gz` and records the speed;
   - compares its `Release` timestamp with the reference from step 1.

Nothing on your system is modified. The script only reads from the network and writes a table.

## Requirements

| Tool | Why | Note |
|---|---|---|
| bash 4+ | `mapfile` etc. | macOS ships bash 3.2. The script re-executes itself with a Homebrew or MacPorts bash if it finds one |
| GNU grep | `grep -P` | |
| GNU date | `date -d` | On macOS, install coreutils with `date` on your PATH |
| curl | all network access | |
| awk | number formatting | any awk |

All of these except awk are checked at startup. If one is missing, the script stops with a message that names it.

## Usage

```
./find-mirror-ubuntu.bash <ARCH> <CODE NAME> <REPO TYPE> [URL LIST FILE]
```

| Argument | Example | Description |
|---|---|---|
| `ARCH` | `amd64`, `arm64`, `riscv64` | Architecture |
| `CODE NAME` | `jammy`, `noble` | Release codename |
| `REPO TYPE` | `main` | One of `main`, `restricted`, `universe`, `multiverse` |
| `URL LIST FILE` | `urls.txt` | Optional. Skip discovery and test only these URLs (one per line, ending with `/`) |

Run the script with no arguments to print this help.

### Environment variables

| Variable | Default | Description |
|---|---|---|
| `RESTRICT` | no limit | Check at most this many mirrors. The primary site is always included |
| `OPT_MAX_CONCURRENCY` | CPU cores | Concurrent existence checks (step 3) |
| `OPT_SPEED_CONCURRENCY` | `1` | Concurrent speed tests (step 4). See [Good to know](#good-to-know) before raising it |
| `OPT_SPEED_SIZE` | `5` | MiB downloaded per speed test |
| `DEBUG` | off | `1`: debug log on stderr and keep temporary files. `3`: also per-download details (HTTP code, size, time, IP) |

## Reading the output

```
Idx  URL                                         Speed(MiB/s)  Delay(sec)
```

| Column | Meaning |
|---|---|
| `Idx` | Position in the tested list. Only used to identify a row |
| `URL` | Mirror URL. This is what goes into your apt sources |
| `Speed(MiB/s)` | Download speed measured from your machine. `0.0` usually means the download failed |
| `Delay(sec)` | How far the mirror is behind the primary site, in seconds. Smaller is better |

How to read `Delay(sec)`:

- `0`: the mirror has the same `Release` as the primary site, so it is up to date.
- A positive number: the mirror is that many seconds behind.
- A negative number: the primary site was updated while the script was running (the reference is taken only once at startup). Treat it as up to date.
- `NA`: the mirror's timestamp couldn't be read. Usually the mirror is broken or unreachable.

## Recipes

### Rank the results

The raw output is in test order. Define this helper once in your shell:

```bash
rank() {
    (read -r header && echo "$header" \
        && sort -k 4n -k 3nr \
        | awk '$4 != "NA" {print; next} {na = na $0 "\n"} END {printf "%s", na}') \
    | column -t
}
```

Then:

```console
$ ./find-mirror-ubuntu.bash arm64 noble main | rank | tee mirrorlist.txt
```

It sorts by delay (smallest first), then by speed (fastest first), and moves the `NA` rows to the bottom.
Plain `sort -n` would treat `NA` as `0` and mix broken mirrors in with up-to-date ones.

### Re-test only a few candidates

Speed changes over time. To re-measure your shortlist without discovering all the mirrors again, extract the URLs from a saved result and pass the file:

```console
$ awk 'NR > 1 && $4 != "NA" {print $2}' mirrorlist.txt | head -n 10 > candidates.txt
$ ./find-mirror-ubuntu.bash arm64 noble main candidates.txt | rank
```

The file must contain URLs only. A saved result table can't be passed as it is.

### Combine several runs

A single run is noisy. Run the script several times (e.g. at different times of day), save each result as `mirrorlist*.txt`, and average them:

```console
$ for f in mirrorlist*.txt; do tail -n +2 "$f"; done \
    | awk '{n[$2]++; s[$2]+=$3; if ($4 != "NA") {nd[$2]++; d[$2]+=$4}}
           END {for (k in n) printf "%s %d %.1f %s\n", k, n[k], s[k]/n[k], (nd[k] ? sprintf("%.0f", d[k]/nd[k]) : "NA")}' \
    | sort -k 2nr -k 4n -k 3nr \
    | (echo "URL Count Speed(MiB/s) Delay(sec)"; cat) | column -t
URL                                          Count  Speed(MiB/s)  Delay(sec)
http://ports.ubuntu.com/ubuntu-ports/        17     8.1           -617
http://ports.ubuntu.com/                     17     7.9           -617
https://jp.mirror.coganng.com/ubuntu-ports/  17     12.2          1868
https://mirror.coganng.com/ubuntu-ports/     17     11.0          1868
...
```

`Count` is how many runs the mirror passed. Mirrors that appear in every run and have small delay are the reliable ones.

### Use a mirror in apt

Pick a URL from the top of the list, and replace the URI in your apt sources with it. On Ubuntu 24.04 and later, edit the `URIs:` line in `/etc/apt/sources.list.d/ubuntu.sources`. On older releases, edit the `deb` lines in `/etc/apt/sources.list`. Then run:

```console
$ sudo apt update
```

## Good to know

- **Concurrent speed tests share your bandwidth.** With `OPT_SPEED_CONCURRENCY` above 1, the run is much faster (28s → 7s for 6 mirrors with 6 jobs), but each mirror gets a share of your line, so absolute speeds are lower. Use it to shortlist, then re-test the shortlist sequentially.
- **Download size affects the speed.** The measured speed includes the time to connect, so a small `OPT_SPEED_SIZE` shows lower speeds (1MiB: 0.5 MiB/s vs. 20MiB: 4.6 MiB/s on the same mirror). Only compare results measured with the same size.
- **Each download is limited to 10 seconds.** With a large size, slow mirrors are measured from a partial download.
- **`RESTRICT` limits mirrors, not URLs.** Each mirror may also be tested under its `ubuntu-ports/` path, so more than `RESTRICT` rows can appear.
- **Development releases.** `Delay(sec)` is based on `dists/<CODE NAME>-updates/`, which may not exist yet before release. Expect `NA` there.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `Error: This program needs bash 4+` | No bash 4+ found. Install one with `brew install bash` (or MacPorts) |
| `Error: This program needs GNU date (date -d).` | Install GNU coreutils and put its `date` before `/bin` on your PATH |
| `Error: It seems that such a combination of ARCH/DIST/REPO does not exist.` | Check the spelling of the arguments. amd64/i386 live on `archive.ubuntu.com`, all other architectures live on `ports.ubuntu.com` |
| Every row has `NA` and `0.0` | The URL list file has a header or extra columns, or your network blocks the mirrors. Try `DEBUG=1` |
| The run seems stuck | The speed test is sequential and takes up to 10 s per mirror. Use `RESTRICT` for a quick trial, or watch the countdown on stderr |

## License

GPL-3.0. See [LICENSE](LICENSE).
