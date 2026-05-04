# Source me to load .env defaults from this directory.
# Existing environment variables take precedence over .env values.
#
# Usage from another bash script in the same dir:
#   source "$(dirname "${BASH_SOURCE[0]}")/_loadenv.sh"

__loadenv_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
__loadenv_file="$__loadenv_dir/.env"

if [ -f "$__loadenv_file" ]; then
    while IFS= read -r __loadenv_line || [ -n "$__loadenv_line" ]; do
        case "$__loadenv_line" in
            ''|\#*|*[[:space:]]\#*) ;;
        esac
        case "$__loadenv_line" in
            ''|\#*) continue ;;
        esac
        [[ "$__loadenv_line" != *=* ]] && continue
        __loadenv_k="${__loadenv_line%%=*}"
        __loadenv_k="${__loadenv_k// /}"
        __loadenv_v="${__loadenv_line#*=}"
        __loadenv_v="${__loadenv_v#\"}"; __loadenv_v="${__loadenv_v%\"}"
        __loadenv_v="${__loadenv_v#\'}"; __loadenv_v="${__loadenv_v%\'}"
        if [ -z "${!__loadenv_k+x}" ]; then
            export "$__loadenv_k=$__loadenv_v"
        fi
    done < "$__loadenv_file"
fi
unset __loadenv_dir __loadenv_file __loadenv_line __loadenv_k __loadenv_v
