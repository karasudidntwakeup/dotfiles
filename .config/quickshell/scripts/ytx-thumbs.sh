#!/bin/sh
# Report cache hits first so an uncached thumbnail cannot delay local images.
cache_dir=$1
shift
missing=""
for id do
    case "$id" in *[!A-Za-z0-9_-]*|'') continue ;; esac
    [ "${#id}" -eq 11 ] || continue
    if [ -s "$cache_dir/$id.jpg" ]; then
        printf '+%s\n' "$id"
    else
        missing="$missing $id"
    fi
done

[ -n "$missing" ] || exit 0
# IDs were validated above and contain no shell separators or globs.
for id in $missing; do
    file="$cache_dir/$id.jpg"
    if [ ! -s "$file" ]; then
        if ! mkdir -p -- "$cache_dir" || ! tmp=$(mktemp "$cache_dir/.thumb-XXXXXXXX"); then
            printf '%s\n' "-$id"
            continue
        fi
        trap 'rm -f -- "$tmp"' EXIT
        trap 'exit 1' HUP INT TERM
        if ! curl -sfL --max-time 10 -o "$tmp" "https://i.ytimg.com/vi/$id/mqdefault.jpg" ||
           [ ! -s "$tmp" ] || ! mv -f -- "$tmp" "$file"; then
            rm -f -- "$tmp"
            printf '%s\n' "-$id"
            continue
        fi
    fi
    printf '+%s\n' "$id"
done
