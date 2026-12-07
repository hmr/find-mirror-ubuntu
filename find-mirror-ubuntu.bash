#!/usr/bin/env bash

# vim: set ft=sh syn=bash fenc=utf-8 ff=unix fixeol et sw=4 ts=4 sts=4:
# shellcheck shell=bash disable=SC1091,SC2155,SC3010,SC3021,SC3037 source=${GPP_HOME}

# find-mirror-ubuntu.bash
# Copyright (C) 2022 hmr
#
# AUTHOR: hmr
# ORIGIN: 2022-08-03
# LICENSE: GPL3.0

PATH=/opt/homebrew/bin:/opt/local/bin:/usr/local/bin:/usr/bin:/usr/sbin:$PATH

# Show usage
function usage() {
    echo "Usage: $0 <arch> <dist> <repo> [<filename>]"
    echo
    echo "  <arch>: Architecture (eg. amd64, i386, arm64, armhf, ppc64el, riscv64, s390x...)"
    echo "  <dist>: Ubuntu version name (eg. focal, jammy, noble ...)"
    echo "  <repo>: Repository type (main, restricted, universe or multiverse)"
    echo "  <filename>: Instead of searching mirror sites, you can use existing file."
    echo
    echo "Environment variables:"
    echo "  DEBUG=<n>: Verbose output to stderr (1: debug info and keep temp files, 3: also curl metrics)."
    echo "  OPT_MAX_CONCURRENCY=<n>: Max number of concurrent existence checks (default: CPU cores)."
    echo "  OPT_SPEED_CONCURRENCY=<n>: Max number of concurrent speed tests (default: 1)."
    echo "      Concurrent downloads share your bandwidth, so measured speeds get lower."
    echo "  OPT_SPEED_SIZE=<n>: Size in MiB to download for each speed test (default: 5)."
    echo "  RESTRICT=<n>: Check at most <n> mirror sites (default: no limit)."
}

# Delete temp file finally
function del_temp_file() {
    if (( DEBUG < 1 )); then
        [[ -n "${TEMP_FILE}" ]] && rm -f "${TEMP_FILE}"
        [[ -n "${TEMP_DIR}" ]] && rm -rf "${TEMP_DIR}"
    fi
    exit
}

# Get number of CPU cores
function get_cpu_cores() {
    local CPU_CORES

    case "$(uname)" in
        Linux)
            if [ -f /proc/cpuinfo ]; then
                CPU_CORES=$(grep -c ^processor /proc/cpuinfo)
            elif command -v nproc > /dev/null; then
                CPU_CORES=$(nproc)
            fi
            ;;
        Darwin)
            CPU_CORES=$(sysctl -n hw.logicalcpu)
            ;;
        CYGWIN*|MINGW32*|MSYS*|MINGW*)
            # Windows (Git Bash, Cygwin, MinGW)
            CPU_CORES=$(wmic cpu get NumberOfLogicalProcessors | awk 'NR==2')
            ;;
        *)
            echo "Unsupported OS"
            return 1
            ;;
    esac

    echo "${CPU_CORES}"
}

# Check the environment
# Args: the script's arguments (passed through when re-executing with a newer bash)
# NOTE: This runs before anything else, so keep it parseable and runnable on bash 3.2.
function check_env() {
    local b

    # bash 4+ is required (mapfile etc.). `#!/usr/bin/env bash` may pick up
    # /bin/bash 3.2 on macOS, so re-execute with a newer bash if one is installed.
    if (( BASH_VERSINFO[0] < 4 )); then
        for b in /opt/homebrew/bin/bash /usr/local/bin/bash /opt/local/bin/bash; do
            if [[ -x ${b} && ${b} != "${BASH}" ]] && "${b}" -c '(( BASH_VERSINFO[0] >= 4 ))' 2> /dev/null; then
                (( DEBUG > 0 )) && echo "Re-executing with ${b}" > /dev/stderr
                exec "${b}" "$0" "$@"
            fi
        done
        echo "Error: This program needs bash 4+ (current: ${BASH_VERSION})." > /dev/stderr
        exit 1
    fi
    if [[ $(date -d @0 +%s 2> /dev/null) != "0" ]]; then
        echo "Error: This program needs GNU date (date -d)." > /dev/stderr
        exit 1
    fi
    if [[ ! $(curl -V 2> /dev/null | head -n 1) =~ curl ]]; then
        echo "Error: This program needs cURL." > /dev/stderr
        exit 1
    fi
    if [[ $(grep -V) =~ "BSD grep" ]]; then
        echo "Error: This program needs GNU Grep" > /dev/stderr
        exit 1
    fi
    if [[ $(pgrep -V 2>& 1) =~ proctools ]]; then
        if (( DEBUG > 0 )); then
            echo "pgrep from proctools detected." > /dev/stderr
        fi
        PGREP_PROCTOOLS=1
    fi
}

# Workaround for pgrep from procps or from proctools
function pgrep_bin() {
    (($# < 1)) && exit 1
    local target_proc=$1

    if (( PGREP_PROCTOOLS > 0 )); then
        pgrep "${target_proc}" | wc -l | tr -d ' '
    else
        pgrep -c "${target_proc}"
    fi
}


# Access to the Release file to check the last update date
function check_last_update() {
    (($# < 1)) && return 1
    local target_url=$1
    local header value content_length last_modified

    (( DEBUG > 0 )) && echo "  Processing $target_url" > /dev/stderr

    # Get HTTP headers
    while IFS=': ' read -r header value
    do
        shopt -s nocasematch
        case "$header" in
            Content-Length)
                content_length="$value"
                ;;
            # Date)
                #   ;&
            Last-Modified)
                # Convert last_modified to epoch
                last_modified=$(date -d "$value" +%s)
                ;;
        esac
        shopt -u nocasematch
    done < <(curl "${CURL_COMMON_OPT[@]}" --head "$target_url")

    if (( DEBUG > 0 )); then
        echo "last_modified=${last_modified}" > /dev/stderr
        echo "content_length=${content_length}" > /dev/stderr
    fi

    echo "${last_modified}"
    echo "${content_length}"
}

# Access to the URL to check existence of DIST/REPO/ARCH
function check_site() {
    (($# < 1)) && return 1
    local target_url=$1

    # Add URL_PATHNAME to target_url
    if [[ "${target_url: -1 : 1}" = "/" ]]; then
        target_url="${target_url}${URL_PATHNAME}"
    else
        target_url="${target_url}/${URL_PATHNAME}"
    fi

    (( DEBUG > 0 )) && echo "  Processing $target_url" > /dev/stderr

    # Retrieve the header for the URL $url/dists/$DIST/$REPO/binary-$ARCH/
    # Check if status code is of the form 2xx or 3xx
    local STATUS_CODE
    STATUS_CODE="$(curl "${CURL_COMMON_OPT[@]}" --head -w "%{response_code}" -o /dev/null "$target_url")"
    case ${STATUS_CODE} in
        2*)
            (( DEBUG > 0 )) && echo "    OK: ${STATUS_CODE} ${target_url}"    > /dev/stderr
            return 2
            ;;
        3*)
            (( DEBUG > 0 )) && echo "    MOVE: ${STATUS_CODE} ${target_url}"  > /dev/stderr
            return 3
            ;;
        4*)
            (( DEBUG > 0 )) && echo "    NG: ${STATUS_CODE} ${target_url}"    > /dev/stderr
            return 4
            ;;
        5*)
            (( DEBUG > 0 )) && echo "    NG: ${STATUS_CODE} ${target_url}"    > /dev/stderr
            return 5
            ;;
        *)
            (( DEBUG > 0 )) && echo "    OTHER: ${STATUS_CODE} ${target_url}" > /dev/stderr
            return 6
            ;;
    esac
}

# Count running jobs only
# Args: none
function running_jobs_count() {
    jobs -r | wc -l
}

# Main loop block for concurrency
function check_site_loop() {
    check_site "${url}"
    if (( $? == 2 )); then
        echo "${url}" >> "${TEMP_FILE}"
    fi
    if ! [[ ${url} =~ .*/ubuntu-ports/ ]]; then
        url="$(echo "${url}" | grep -Po "https*://.*?/")ubuntu-ports/"
        check_site "${url}"
        if (( $? == 2 )); then
            echo "${url}" >> "${TEMP_FILE}"
        fi
    fi
}

# First, we retrieve the Launchpad mirror list, and massage it to obtain a newline-separated list of HTTP mirror
function make_mirror_list() {
    local funcname="make_mirror_list" url=""
    if [[ $# -lt 1 ]]; then
        echo "${funcname}(): Argument needed." > /dev/stderr
        return 1
    fi
    local listfile=$1
    if ! [[ -r ${listfile} ]]; then
        echo "${funcname}(): file '${listfile}' can't read." > /dev/stderr
        return 2
    fi

    echo -n "Fetching mirror list from '${OFFICIAL_MIRROR_PAGE}'" > /dev/stderr
    MIRROR_LIST+=( "${ORIGINAL_PORTS_SITE}" "${FIXED_SITES[@]}" )
    # Don't use CURL_COMMON_OPT to this curl
    for url in $(curl -s $OFFICIAL_MIRROR_PAGE | grep -Po 'https*://.*(?=">https*</a>)'); do
        MIRROR_LIST+=( "$url" )
    done
    echo " Done. Total ${#MIRROR_LIST[@]} sites." > /dev/stderr

    # Limit the number of sites to check
    if (( RESTRICT > 0 && ${#MIRROR_LIST[@]} > RESTRICT )); then
        MIRROR_LIST=( "${MIRROR_LIST[@]:0:RESTRICT}" )
        echo "RESTRICT=${RESTRICT}: checking only the first ${RESTRICT} sites." > /dev/stderr
    fi
    local max=${#MIRROR_LIST[@]}

        local count=1
        for url in "${MIRROR_LIST[@]}"; do
            echo "[${count}/${max}] ${url}" > /dev/stderr

            # Concurrent execution
            # Sleep if the num of processes reaches the limit
            throttle "${OPT_MAX_CONCURRENCY}"
            check_site_loop &
            C_PID+=($!)
            sleep 0.05

            (( count++ ))
        done

        # Wait for threads
        for PID in "${C_PID[@]}"; do
            wait "${PID}"
        done
}

# Wait until the number of running background jobs drops below the limit
# Args: max
function throttle() {
    local max=$1
    while (( $(running_jobs_count) >= max )); do
        sleep 0.2
    done
}

# Measure download speed and mirroring delay of one site
# Args: idx url
# Output: one line "idx url speed(MiB/s) delay(sec)" to stdout
#         delay is "NA" when the timestamp can't be obtained
function measure_site() {
    (($# < 2)) && return 1
    local idx=$1 url=$2
    local res speed_bps code size time_total remote_ip effective_url speed delay
    local -a url_release

    # Download up to the first OPT_SPEED_SIZE MiB of Contents-<ARCH>.gz
    # (byte range end is inclusive, hence -1)
    res="$(curl "${CURL_COMMON_OPT[@]}" \
        -w '%{speed_download}|%{response_code}|%{size_download}|%{time_total}|%{remote_ip}|%{url_effective}' \
        -r 0-$(( OPT_SPEED_SIZE * 1024 * 1024 - 1 )) -o /dev/null "${url}${URL_PATHNAME_DL}")"
    IFS='|' read -r speed_bps code size time_total remote_ip effective_url <<< "${res}"
    if (( DEBUG > 2 )); then
        echo "  [${idx}] ${url} code=${code} size=${size} speed=${speed_bps}" \
            "time_total=${time_total} remote_ip=${remote_ip} effective_url=${effective_url}" > /dev/stderr
    fi
    speed=$(awk -v s="${speed_bps:-0}" 'BEGIN { printf "%.1f", s / 1048576 }')

    # Compare the last update date of Release file with the primary site
    mapfile -t url_release < <(check_last_update "${url}${RELEASE_PATHNAME}")
    if [[ -n ${url_release[0]} && -n ${PORTS_RELEASE[0]} ]]; then
        delay=$(( PORTS_RELEASE[0] - url_release[0] ))
    else
        delay="NA"
    fi

    printf '%s %s %s %s\n' "${idx}" "${url}" "${speed}" "${delay}"
}

# Measure all the sites in the list, OPT_SPEED_CONCURRENCY sites at a time
# Args: listfile
function speed_test () {
    local funcname="speed_test"
    if [[ $# -lt 1 ]]; then
        echo "${funcname}(): Argument needed." > /dev/stderr
        return 1
    fi
    local listfile=$1
    if ! [[ -r ${listfile} ]]; then
        echo "${funcname}(): file '${listfile}' can't read." > /dev/stderr
        return 2
    fi

    local lines url idx=0 pid
    local -a pids=()

    lines=$(sort -u "${listfile}" | wc -l | tr -d " ")

    echo "Num of mirror sites to check: ${lines}" > /dev/stderr
    echo "Arch: ${ARCH}, Dist: ${DIST}, Repo: ${REPO}, Concurrency: ${OPT_SPEED_CONCURRENCY}, Size: ${OPT_SPEED_SIZE}MiB" > /dev/stderr

    # Each job writes its result line into its own file to avoid interleaved output
    while read -r url; do
        idx=$(( idx + 1 ))
        throttle "${OPT_SPEED_CONCURRENCY}"
        echo -n "$(( lines - idx + 1 )) " > /dev/stderr
        measure_site "${idx}" "${url}" > "${TEMP_DIR}/$(printf '%08d' "${idx}")" &
        pids+=($!)
    done < <(sort -u "${listfile}")

    for pid in "${pids[@]}"; do
        wait "${pid}"
    done
    echo > /dev/stderr

    # Output in the order of the index
    echo "Idx URL Speed(MiB/s) Delay(sec)"
    if (( idx > 0 )); then
        cat "${TEMP_DIR}"/*
    fi
}

# =======================================================================================
# Definitions
# =======================================================================================
# Check the environment first, before using any external tool or bash 4+ feature
check_env "$@"

if [[ $# -lt 3 ]]; then
    usage
    exit
fi

trap del_temp_file SIGHUP SIGINT SIGQUIT SIGABRT SIGTERM ERR EXIT

# The architecture you're looking for (e.g. amd64, arm64, armhf, ppc64el, riscv64, s390x...).
# See https://ubuntu.com/project/docs/how-ubuntu-is-made/concepts/supported-architectures/
ARCH=$1
# The Ubuntu distribution you need (e.g., precise, saucy, trusty, ...)
# See https://ubuntu.com/project/docs/release-team/list-of-releases
DIST=$2
# The repository you're looking for (main, restricted, universe, multiverse)
# See https://ubuntu.com/project/docs/how-ubuntu-is-made/concepts/package-archive/
REPO=$3

MIRROR_FILE=$4

# Max concurrency
OPT_MAX_CONCURRENCY=$(( OPT_MAX_CONCURRENCY ? OPT_MAX_CONCURRENCY : $(get_cpu_cores || echo 4) ))

# Max number of mirror sites to check (unset or empty: no limit)
if [[ -n ${RESTRICT} && ! ${RESTRICT} =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: RESTRICT must be a positive integer: '${RESTRICT}'" > /dev/stderr
    exit 1
fi

# Max concurrency of speed tests (default: 1 = sequential, for accurate measurement)
OPT_SPEED_CONCURRENCY=${OPT_SPEED_CONCURRENCY:-1}
if [[ ! ${OPT_SPEED_CONCURRENCY} =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: OPT_SPEED_CONCURRENCY must be a positive integer: '${OPT_SPEED_CONCURRENCY}'" > /dev/stderr
    exit 1
fi

# Size in MiB to download for each speed test (default: 5)
OPT_SPEED_SIZE=${OPT_SPEED_SIZE:-5}
if [[ ! ${OPT_SPEED_SIZE} =~ ^[1-9][0-9]*$ ]]; then
    echo "Error: OPT_SPEED_SIZE must be a positive integer (MiB): '${OPT_SPEED_SIZE}'" > /dev/stderr
    exit 1
fi

# Common curl options
CURL_COMMON_OPT=("--silent" "--location" "--connect-timeout" "5" "--max-time" "10")

# URL of the Launchpad mirror list
OFFICIAL_MIRROR_PAGE="https://launchpad.net/ubuntu/+archivemirrors"

# Primary site
if [[ $ARCH =~ (i386|amd64) ]]; then
    ORIGINAL_PORTS_SITE="http://archive.ubuntu.com/ubuntu/" # i386/amd64
else
    ORIGINAL_PORTS_SITE="http://ports.ubuntu.com/"                  # Other architectures
fi

# Sites to add in addition to the officieal mirror list
FIXED_SITES=("${FIXED_SITES[@]}" "http://ftp.yz.yamagata-u.ac.jp/pub/linux/ubuntu/ports/")

# Path to the target DIST, REPO and ARCH
URL_PATHNAME="dists/${DIST}/${REPO}/binary-${ARCH}/"

# Path to the file to compare timestamp
# NOTE: By design, existence is checked under dists/${DIST}/ while the timestamp is
#       taken from dists/${DIST}-updates/. For a development release, -updates may be
#       missing or stale, and Delay may then be "NA" or less meaningful.
RELEASE_PATHNAME="dists/${DIST}-updates/${REPO}/binary-${ARCH}/Release"

# Path to the file to measure download speed
URL_PATHNAME_DL="dists/${DIST}/Contents-${ARCH}.gz"

# Internal use variables
TEMP_FILE="$(mktemp)"
TEMP_DIR="$(mktemp -d)"
MIRROR_LIST=()

# =======================================================================================
# Entry point
# =======================================================================================
(( DEBUG )) && echo "${TEMP_FILE} ${TEMP_DIR}" > /dev/stderr
echo "Concurrency: ${OPT_MAX_CONCURRENCY}" > /dev/stderr

# Reference timestamp of the primary site, used to calculate Delay in both modes
# NOTE: By design, the reference timestamp is fetched only once here. If the primary
#       site updates during the run, mirrors may appear newer and Delay goes negative.
mapfile -t PORTS_RELEASE < <(check_last_update "${ORIGINAL_PORTS_SITE}${RELEASE_PATHNAME}")
if [[ -z ${PORTS_RELEASE[0]} ]]; then
    echo "Error: It seems that such a combination of ARCH/DIST/REPO does not exist." > /dev/stderr
    exit 1
fi
echo "${ORIGINAL_PORTS_SITE}${RELEASE_PATHNAME} timestamp: $(date -d "@${PORTS_RELEASE[0]}" +'%Y-%m-%d %H:%M:%S %Z')" > /dev/stderr

if [[ -n ${MIRROR_FILE} ]]; then
    if (( RESTRICT > 0 )); then
        if ! [[ -r ${MIRROR_FILE} ]]; then
            echo "Error: file '${MIRROR_FILE}' can't read." > /dev/stderr
            exit 1
        fi
        echo "RESTRICT=${RESTRICT}: checking only the first ${RESTRICT} sites." > /dev/stderr
        sort -u "${MIRROR_FILE}" | head -n "${RESTRICT}" > "${TEMP_FILE}"
        speed_test "${TEMP_FILE}"
    else
        speed_test "${MIRROR_FILE}"
    fi
    exit
fi

make_mirror_list "${TEMP_FILE}"

#echo "Wait for 30 secs..."
#sleep 30
#cat "${TEMP_FILE}"
echo > /dev/stderr

echo "Checking download speed." > /dev/stderr
echo "Wait until all the processes have finished..." > /dev/stderr
speed_test "${TEMP_FILE}" # | sort -k 3nr | column -t

