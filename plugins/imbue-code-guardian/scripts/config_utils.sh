#!/usr/bin/env bash
set -euo pipefail
#
# config_utils.sh
#
# Shared config-reading utilities. Source this file, then call read_json_config.
#
# Usage:
#   source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config_utils.sh"
#   val=$(read_json_config "path/to/config.json" "key_name" "default_value")
#   val=$(read_json_config "path/to/config.json" "nested.key" "default_value")
#   read_json_config_into val "path/to/config.json" "nested.key" "default_value"
#
# Lookup precedence (first non-empty wins):
#   1. Environment variable CODE_GUARDIAN_<KEY> (dotted key uppercased, dots
#      replaced with double underscores so the section boundary is recoverable;
#      e.g. "stop_hook.base_branch" -> CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH).
#   2. The .local.json sibling of the config file (e.g. settings.local.json).
#   3. The config file itself.
#   4. The provided default.
#
# Local configs are gitignored and take precedence over checked-in configs.
# Env vars take precedence over both, so per-process / per-agent overrides
# work without touching any file.
#
# A config file and its .local.json sibling are parsed once per process, by one
# jq, and every later read is answered from what that found: the Stop hook reads
# some twenty settings on every turn, and each process start is slow on a
# sandboxed host. The parse is kept by the shell that asked for it, so a script
# that reads through command substitution ($(read_json_config ...)) should call
# load_json_config first, or use the _into forms, which read in the calling
# shell. forget_json_configs drops what was parsed, for a caller that knows the
# files changed under it.

# Set the variable named $1 to the env-var override name for config key $2.
# Built without starting a process where bash allows: the Stop hook reads its
# config on every turn, and each process start is slow on a sandboxed host.
_config_env_var_name() {
    local name="${2//./__}"
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        name="${name^^}"
    else
        name=$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')
    fi
    printf -v "$1" 'CODE_GUARDIAN_%s' "$name"
}

# What the parsed config files hold, one line per setting:
#   <config path><US><L|M><TAB><kind><TAB><dotted key>[<TAB><value>]
# L is the .local.json sibling and M the config file itself. The kinds:
#   S  a string, number or boolean, with its value
#   A  one element of an array of such values, in order, with its value
#   E  an array of such values (present even when it has no elements)
#   C  an object, or an array holding one; read from the file when asked for
# A value has its backslashes doubled and its newlines written as \n, so it
# stays on its line and printf's %b turns it back. A setting whose path holds a
# key with a dot or a tab in it is left out: a dotted name never reached it in
# jq, and a tab would split its line into the wrong fields.
_CONFIG_SETTINGS=$'\n'
# The config paths already parsed, one per line.
_CONFIG_PARSED_PATHS=$'\n'
_CONFIG_UNIT_SEPARATOR=$'\x1f'

# Print the settings lines of the given files, each tagged L when it is $2.
_config_print_settings() { # <config_path> <local_path> <file>...
    local config_path="$1" local_path="$2"
    shift 2
    jq -r --arg config_path "$config_path" --arg local_path "$local_path" --arg separator "$_CONFIG_UNIT_SEPARATOR" '
        def escaped: tostring | split("\\") | join("\\\\") | split("\n") | join("\\n");
        def is_plain: type == "string" or type == "number" or type == "boolean";
        . as $document
        | (if input_filename == $local_path then "L" else "M" end) as $tag
        | paths
        | select(all(.[]; type == "string" and ((contains(".") or contains("\t")) | not))) as $path
        | ($document | getpath($path)) as $value
        | ($path | join(".")) as $key
        | (if ($value | type) == "array" then
              if ($value | all(.[]; is_plain)) then
                  ([$tag, "E", $key] | join("\t")),
                  ($value[] | [$tag, "A", $key, escaped] | join("\t"))
              else ([$tag, "C", $key] | join("\t")) end
          elif ($value | type) == "object" then ([$tag, "C", $key] | join("\t"))
          elif ($value | is_plain) then ([$tag, "S", $key, ($value | escaped)] | join("\t"))
          else empty end)
        | $config_path + $separator + .' "$@" 2>/dev/null
}

# Parse a config file and its .local.json sibling, unless this shell already has.
load_json_config() { # <config_path>
    local config_path="${1#./}"
    case "$_CONFIG_PARSED_PATHS" in
        *$'\n'"$config_path"$'\n'*) return 0 ;;
    esac
    _CONFIG_PARSED_PATHS="$_CONFIG_PARSED_PATHS$config_path"$'\n'

    local local_path="${config_path%.json}.local.json" settings file
    local -a files=()
    [ -f "$local_path" ] && files+=("$local_path")
    [ -f "$config_path" ] && files+=("$config_path")
    [ "${#files[@]}" -gt 0 ] || return 0

    if ! settings=$(_config_print_settings "$config_path" "$local_path" "${files[@]}"); then
        # jq stops at the first file it cannot parse; a file that is not valid
        # JSON holds no settings, and the other is still read.
        settings=""
        for file in "${files[@]}"; do
            settings="$settings$(_config_print_settings "$config_path" "$local_path" "$file" || true)"$'\n'
        done
    fi
    [ -n "$settings" ] || return 0
    _CONFIG_SETTINGS="$_CONFIG_SETTINGS$settings"$'\n'
}

# Drop every parsed config, so the next read parses its files again.
forget_json_configs() {
    _CONFIG_SETTINGS=$'\n'
    _CONFIG_PARSED_PATHS=$'\n'
}

# Set the variable named $1 to the settings-line value $2 as the file held it.
# bash 3.2's printf leaves the variable alone when it has nothing to print.
_config_unescape() {
    if [ -z "$2" ]; then
        eval "$1=''"
    else
        printf -v "$1" '%b' "$2"
    fi
}

# Set the variable named $1 to $2.
_config_assign() {
    if [ -z "$2" ]; then
        eval "$1=''"
    else
        printf -v "$1" '%s' "$2"
    fi
}

# Set the variable named $1 to the setting $2 without its trailing newlines:
# command substitution drops them, and every reader of a setting has always
# gone through one.
_config_assign_setting() {
    local _config_setting="$2"
    while [ "${_config_setting%$'\n'}" != "$_config_setting" ]; do
        _config_setting="${_config_setting%$'\n'}"
    done
    _config_assign "$1" "$_config_setting"
}

# Look up <key> in the <L|M> file of a parsed config. Returns 0 with the value
# in _CONFIG_VALUE for a string, number or boolean; 2 when the key holds an
# array or an object; 1 when the file does not set it.
_config_find_value() { # <config_path> <L|M> <key>
    local line_start=$'\n'"$1$_CONFIG_UNIT_SEPARATOR$2"$'\t' key="$3" rest
    case "$_CONFIG_SETTINGS" in
        *"${line_start}S"$'\t'"$key"$'\t'*)
            rest="${_CONFIG_SETTINGS#*"${line_start}S"$'\t'"$key"$'\t'}"
            _config_unescape _CONFIG_VALUE "${rest%%$'\n'*}"
            _config_assign_setting _CONFIG_VALUE "$_CONFIG_VALUE"
            return 0
            ;;
        *"${line_start}E"$'\t'"$key"$'\n'* | *"${line_start}C"$'\t'"$key"$'\n'*)
            return 2
            ;;
    esac
    return 1
}

# Set the variable named $1 to a single key of a JSON config file, with env-var
# and local-override support.
# Args: <variable> <config_path> <key> <default>
read_json_config_into() {
    # A leading ./ is dropped so one file is parsed once however a caller spells it
    local _config_variable="$1" _config_path="${2#./}" _config_key="$3" _config_default="$4"

    # Env-var override: CODE_GUARDIAN_<KEY uppercased, dots -> __>
    local _config_env_var
    _config_env_var_name _config_env_var "$_config_key"
    if [ -n "${!_config_env_var:-}" ]; then
        _config_assign_setting "$_config_variable" "${!_config_env_var}"
        return
    fi

    load_json_config "$_config_path"

    # Local overrides take precedence.
    local _config_tag _config_file _config_status _config_found
    for _config_tag in L M; do
        _config_status=0
        _config_find_value "$_config_path" "$_config_tag" "$_config_key" || _config_status=$?
        _config_found=""
        if [ "$_config_status" -eq 0 ]; then
            _config_found="$_CONFIG_VALUE"
        elif [ "$_config_status" -eq 2 ]; then
            # Derive .local.json path: foo/bar.json -> foo/bar.local.json
            _config_file="$_config_path"
            [ "$_config_tag" = L ] && _config_file="${_config_path%.json}.local.json"
            # Dotted keys like "ci.is_enabled" are already jq paths once prefixed with a dot
            _config_found=$(jq -r "if .$_config_key == null then empty else .$_config_key end" "$_config_file" 2>/dev/null) || true
        fi
        if [ -n "$_config_found" ]; then
            _config_assign "$_config_variable" "$_config_found"
            return
        fi
    done
    _config_assign_setting "$_config_variable" "$_config_default"
}

# Read a single key from a JSON config file with env-var and local-override
# support.
# Args: <config_path> <key> <default>
read_json_config() {
    local value
    read_json_config_into value "$1" "$2" "$3"
    echo "$value"
}

# Set the variable named $1 to a JSON array of strings from a config file, one
# element per line (empty when the key is absent or the array has no elements).
# Same lookup precedence as read_json_config (env var -> local -> main). The env
# var value, if set, is parsed as a JSON array. An explicit array in a
# higher-precedence file wins even when empty, so a local override can clear a
# list defined in the checked-in config.
# Args: <variable> <config_path> <key>
read_json_array_into() {
    local _config_variable="$1" _config_path="${2#./}" _config_key="$3"
    local _config_lines=""

    local _config_env_var
    _config_env_var_name _config_env_var "$_config_key"
    if [ -n "${!_config_env_var:-}" ]; then
        _config_lines=$(echo "${!_config_env_var}" | jq -r '.[]' 2>/dev/null) || true
        _config_assign "$_config_variable" "$_config_lines"
        return
    fi

    load_json_config "$_config_path"

    local _config_tag _config_file _config_line_start _config_rest _config_element
    for _config_tag in L M; do
        _config_line_start=$'\n'"$_config_path$_CONFIG_UNIT_SEPARATOR$_config_tag"$'\t'
        case "$_CONFIG_SETTINGS" in
            *"${_config_line_start}E"$'\t'"$_config_key"$'\n'*)
                _config_rest="$_CONFIG_SETTINGS"
                while :; do
                    case "$_config_rest" in
                        *"${_config_line_start}A"$'\t'"$_config_key"$'\t'*) ;;
                        *) break ;;
                    esac
                    _config_rest="${_config_rest#*"${_config_line_start}A"$'\t'"$_config_key"$'\t'}"
                    _config_unescape _config_element "${_config_rest%%$'\n'*}"
                    _config_lines="$_config_lines$_config_element"$'\n'
                    # The next element's line starts at the newline this one ends on
                    _config_rest=$'\n'"${_config_rest#*$'\n'}"
                done
                _config_assign "$_config_variable" "${_config_lines%$'\n'}"
                return
                ;;
            *"${_config_line_start}C"$'\t'"$_config_key"$'\n'*)
                _config_file="$_config_path"
                [ "$_config_tag" = L ] && _config_file="${_config_path%.json}.local.json"
                if jq -e ".$_config_key | arrays" "$_config_file" >/dev/null 2>&1; then
                    _config_lines=$(jq -r ".${_config_key}[]" "$_config_file" 2>/dev/null) || true
                    _config_assign "$_config_variable" "$_config_lines"
                    return
                fi
                ;;
        esac
    done
    _config_assign "$_config_variable" ""
}

# Read a JSON array of strings from a config file, emitting one element per line.
# Emits nothing if the key is absent.
# Args: <config_path> <key>
read_json_array() {
    local lines
    read_json_array_into lines "$1" "$2"
    [ -n "$lines" ] || return 0
    printf '%s\n' "$lines"
}
