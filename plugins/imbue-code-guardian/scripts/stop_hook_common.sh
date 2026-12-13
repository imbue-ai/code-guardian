#!/usr/bin/env bash
set -euo pipefail
#
# stop_hook_common.sh
#
# Shared function definitions for stop hook scripts. Source this file to get
# logging helpers and retry_command.
#
# Self-contained -- no external dependencies beyond standard POSIX utilities.
#
# Before sourcing, set:
#   STOP_HOOK_LOG          - path to JSONL log file (optional; empty = no file logging)
#   STOP_HOOK_SCRIPT_NAME  - script name for log entries (default: "unknown")

# Colors for output (disabled if not a terminal)
if [[ -t 2 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[0;33m'
    NC='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    NC=''
fi

STOP_HOOK_LOG="${STOP_HOOK_LOG:-}"
STOP_HOOK_SCRIPT_NAME="${STOP_HOOK_SCRIPT_NAME:-unknown}"

# ---------------------------------------------------------------------------
# Timestamp generation (portable: Linux + macOS)
# ---------------------------------------------------------------------------
# A log line is written at every step of a hook that runs at the end of every
# turn, so it starts no process where bash can do the work itself: each process
# start is slow on a sandboxed host. bash 5 reads the clock and formats the
# time on its own; an older one starts date (or perl, for sub-second precision
# where date has none).
_STOP_HOOK_TIMESTAMP_METHOD=""

_detect_timestamp_method() {
    # Taken only when this bash formats a time in the zone a command names for
    # it, which the two readings of the epoch below show
    local utc_hour="" offset_hour=""
    if [[ -n "${EPOCHREALTIME:-}" ]]; then
        TZ=UTC printf -v utc_hour '%(%H)T' 0 2>/dev/null || true
        TZ=XXX-9 printf -v offset_hour '%(%H)T' 0 2>/dev/null || true
        if [[ "$utc_hour" == "00" && "$offset_hour" == "09" ]]; then
            _STOP_HOOK_TIMESTAMP_METHOD="bash"
            return
        fi
    fi
    local test_ts
    test_ts=$(date -u +"%Y-%m-%dT%H:%M:%S.%NZ" 2>/dev/null) || true
    if [[ "$test_ts" != *"%N"* ]]; then
        _STOP_HOOK_TIMESTAMP_METHOD="gnu"
        return
    fi
    if perl -MTime::HiRes=gettimeofday -e '1' 2>/dev/null; then
        _STOP_HOOK_TIMESTAMP_METHOD="perl"
        return
    fi
    _STOP_HOOK_TIMESTAMP_METHOD="basic"
}

_detect_timestamp_method

# Set _STOP_HOOK_TIMESTAMP to the current time.
_read_timestamp() {
    local now
    case "$_STOP_HOOK_TIMESTAMP_METHOD" in
        bash)
            # One reading gives the seconds and their six-digit fraction; some locales write its decimal point as a comma
            now="$EPOCHREALTIME"
            TZ=UTC printf -v _STOP_HOOK_TIMESTAMP '%(%Y-%m-%dT%H:%M:%S)T.%s000Z' "${now%[.,]*}" "${now#*[.,]}"
            ;;
        gnu)
            _STOP_HOOK_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%S.%NZ")
            ;;
        perl)
            _STOP_HOOK_TIMESTAMP=$(perl -MTime::HiRes=gettimeofday -MPOSIX=strftime \
                -e '($s,$us)=gettimeofday();printf "%s.%09dZ\n",strftime("%Y-%m-%dT%H:%M:%S",gmtime($s)),$us*1000')
            ;;
        basic)
            _STOP_HOOK_TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%S.000000000Z")
            ;;
    esac
}

_timestamp() {
    _read_timestamp
    printf '%s\n' "$_STOP_HOOK_TIMESTAMP"
}

# ---------------------------------------------------------------------------
# JSON escaping
# ---------------------------------------------------------------------------
_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

# ---------------------------------------------------------------------------
# JSONL file logging
# ---------------------------------------------------------------------------
_log_to_file() {
    local level="$1"
    local msg="$2"
    if [[ -z "$STOP_HOOK_LOG" ]]; then
        return
    fi
    local eid escaped_msg log_dir
    _read_timestamp
    if [[ -n "${SRANDOM:-}" ]]; then
        printf -v eid 'evt-%08x%08x%08x%08x' "$SRANDOM" "$SRANDOM" "$SRANDOM" "$SRANDOM"
    else
        eid="evt-$(head -c 16 /dev/urandom | xxd -p)"
    fi
    escaped_msg="${msg//\\/\\\\}"
    escaped_msg="${escaped_msg//\"/\\\"}"
    escaped_msg="${escaped_msg//$'\n'/\\n}"
    escaped_msg="${escaped_msg//$'\r'/\\r}"
    escaped_msg="${escaped_msg//$'\t'/\\t}"
    case "$STOP_HOOK_LOG" in
        */*) log_dir="${STOP_HOOK_LOG%/*}" ;;
        *) log_dir="." ;;
    esac
    if [[ ! -d "$log_dir" ]]; then
        mkdir -p "$log_dir" 2>/dev/null || true
    fi
    printf '{"timestamp":"%s","type":"stop_hook","event_id":"%s","source":"%s","level":"%s","message":"%s","pid":%s}\n' \
        "$_STOP_HOOK_TIMESTAMP" "$eid" "$STOP_HOOK_SCRIPT_NAME" "$level" "$escaped_msg" "$$" >> "$STOP_HOOK_LOG"
}

# ---------------------------------------------------------------------------
# Console + file logging helpers
# ---------------------------------------------------------------------------
log_error() {
    echo -e "${RED}ERROR: $1${NC}" >&2
    _log_to_file "ERROR" "$1"
}

log_warn() {
    echo -e "${YELLOW}WARN: $1${NC}" >&2
    _log_to_file "WARNING" "$1"
}

log_info() {
    echo -e "${GREEN}$1${NC}"
    _log_to_file "INFO" "$1"
}

log_debug() {
    _log_to_file "DEBUG" "$1"
}

# ---------------------------------------------------------------------------
# Retry a command with exponential backoff
# Usage: retry_command <max_retries> <command...>
# ---------------------------------------------------------------------------
retry_command() {
    local max_retries=$1
    shift
    local attempt=1
    local wait_time=1

    while [[ $attempt -le $max_retries ]]; do
        if "$@"; then
            return 0
        fi

        if [[ $attempt -lt $max_retries ]]; then
            log_warn "Command failed (attempt $attempt/$max_retries), retrying in ${wait_time}s..."
            sleep "$wait_time"
            wait_time=$((wait_time * 2))
        fi
        attempt=$((attempt + 1))
    done

    log_error "Command failed after $max_retries attempts: $*"
    return 1
}
