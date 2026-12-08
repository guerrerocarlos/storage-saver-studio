#!/bin/bash
# Shared numeric SemVer validation for the build, release and bump scripts.
valid_version() {
    [[ "$1" =~ ^(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ ]]
}
read_version() {
    local file="$1" value
    value="$(cat "$file")"
    if ! valid_version "$value"; then
        echo "Invalid version in $file: expected MAJOR.MINOR.PATCH" >&2
        return 1
    fi
    printf '%s\n' "$value"
}
version_is_newer() {
    local left="$1" right="$2" i
    local a b
    valid_version "$left" && valid_version "$right" || return 1
    IFS=. read -r -a a <<< "$left"
    IFS=. read -r -a b <<< "$right"
    for i in 0 1 2; do
        (( a[i] > b[i] )) && return 0
        (( a[i] < b[i] )) && return 1
    done
    return 1
}
