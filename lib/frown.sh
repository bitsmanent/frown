#!/usr/bin/env bash
# frown: primitive library. Functions only, no side effects on source.
# The runner (bin/frown) sources this, calls _fr_start, then sources the profile.

log() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
die() { log "error: $*"; exit 1; }

# Whole-run lock. To remove the file race-free, every acquirer reopens the
# path after flock and compares inodes: on mismatch the inode is an orphan
# (replaced by a holder that exited) and we retry.
# NOTE: no 2>/dev/null on the exec below: redirections on exec-without-command
# are permanent for the shell and would silence stderr for the whole run.
_fr_lock() {
    local f=$1 fd2
    while :; do
        exec {_FR_FD}>>"$f" || die "cannot open lock: $f"
        flock -w "${FR_LOCK_WAIT:-10}" "$_FR_FD" || die "lock busy: $f"
        if exec {fd2}<"$f"; then
            if [ "$(stat -Lc '%d:%i' "/proc/self/fd/$_FR_FD")" = \
                 "$(stat -Lc '%d:%i' "/proc/self/fd/$fd2")" ]; then
                exec {fd2}<&-
                _FR_LOCK=$f
                return 0
            fi
            exec {fd2}<&-
        fi
        exec {_FR_FD}>&-
    done
}

_fr_unlock() {
    [ -n "${_FR_LOCK:-}" ] || return 0
    rm -f -- "$_FR_LOCK" || :    # holders only: nobody can have taken the path
    exec {_FR_FD}>&-
    unset _FR_LOCK
}

# _fr_start: runner-only lifecycle. Shell options, traps, whole-run lock.
# bin/frown calls it before sourcing the profile; profiles never call it.
_fr_start() {
    set -Eeuo pipefail
    trap '_fr_unlock' EXIT
    trap '_fr_unlock; exit 130' INT TERM
    case ${FR_LOCK:-auto} in
        none) ;;
        auto) _fr_lock "${XDG_RUNTIME_DIR:-/run/user/$UID}/frown.${FR_PROFILE:-${0##*/}}.lock" ;;
        *)    _fr_lock "$FR_LOCK" ;;
    esac
}

# use NAME: load NAME.sh from FROWN_PLUGINS (definition-only), once per process.
use() {
    local name=${1:-} f
    [ -n "$name" ] || die "usage: use NAME"
    [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid plugin name: $name"
    case " ${_FR_USED:-} " in
        *" $name "*) return 0 ;;
    esac
    [ -n "${FROWN_PLUGINS:-}" ] || die "FROWN_PLUGINS is not set"
    f=$(_fr_pick "$FROWN_PLUGINS" "$name" .sh) || die "plugin not found: $name"
    . "$f"
    _FR_USED="${_FR_USED:-}${_FR_USED:+ }$name"
}

# _fr_pick DIRLIST NAME EXT: first existing DIR/NAME.EXT in a colon-separated
# list; the first match wins, so a user directory shadows the distribution.
_fr_pick() {
    local d p
    local -a dirs
    IFS=: read -ra dirs <<<"$1"
    for d in ${dirs[@]+"${dirs[@]}"}; do
        [ -n "$d" ] || continue
        p=$d/$2$3
        [ -f "$p" ] && { printf '%s\n' "$p"; return 0; }
    done
    return 1
}

# list_profiles DIRLIST: effective view of the profiles, first match wins:
# a shadowed name is not listed.
list_profiles() {
    local d f b
    local -A seen=()
    local -a dirs
    IFS=: read -ra dirs <<<"$1"
    for d in ${dirs[@]+"${dirs[@]}"}; do
        { [ -n "$d" ] && [ -d "$d" ]; } || continue
        for f in "$d"/*.sh; do
            [ -f "$f" ] || continue
            b=${f##*/}; b=${b%.sh}
            [ -n "${seen[$b]:-}" ] || { seen[$b]=1; printf '%s\n' "$b"; }
        done
    done
}

# copy SRC DST: DST is always the exact target; a directory source merges
# into DST (content merge), never implicit nesting.
copy() {
    local src=${1%/} dst=${2%/}
    [ -e "$src" ] || die "missing source: $1"
    if [ -d "$src" ]; then
        _fr_rsync copy "$src/" "$dst"
    else
        [ ! -d "$dst" ] || die "copy: $dst is a directory, give the target file"
        _fr_rsync copy "$src" "$dst"
    fi
}

# mirror SRC DST: the content of SRC/ becomes the content of DST/ (--delete).
mirror() {
    [ -d "$1" ] || die "mirror: not a directory: $1"
    _fr_rsync mirror "${1%/}/" "${2%/}"
}

# capture DST CMD...: stdout of the command -> DST via temp + mv (atomic).
# A single CMD argument is evaluated with eval in the current shell (shell
# syntax, module functions); several arguments are executed directly as argv,
# preserving word boundaries: capture "$dst" pg_dump -Fc -d "$db".
# Missing parents of DST are created.
capture() {
    [ $# -ge 2 ] || die "usage: capture DST CMD..."
    local dst=$1 rc=0 tmp what
    shift
    mkdir -p -- "$(dirname -- "$dst")"
    tmp=${dst}.tmp.$$
    if [ $# -eq 1 ]; then
        what=$1
    else
        what=$(printf '%q ' "$@")
        what=${what% }
    fi
    log "capture $dst <- $what"
    if [ $# -eq 1 ]; then
        eval "$1" >"$tmp" || rc=$?
    else
        "$@" >"$tmp" || rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        rm -f -- "$tmp"
        die "command failed (exit $rc): $what"
    fi
    mv -f -- "$tmp" "$dst"
}

# copy_map FILE ROOT: manual .map, lines "source<TAB>relative-path" (# comments).
copy_map() {
    local file=$1 root=${2%/} src dst
    while IFS=$'\t' read -r src dst || [ -n "$src" ]; do
        case $src in ''|'#'*) continue ;; esac
        [ -n "$dst" ] || die "$file: missing destination for: $src"
        src=${src/#\~/$HOME}
        copy "$src" "$root/$dst"
    done <"$file"
}

# _fr_rsync MODE SRC DST: the only place that invokes rsync. Dry-run +
# pre-flight threshold: if the guard aborts, nothing has been touched.
_fr_rsync() {
    local mode=$1 src=$2 dst=$3 out n d rc
    local -a f=(-a)
    [ -n "${FR_RESUME:-}" ] && f+=(--partial --append-verify)
    [ "$mode" = mirror ] && f+=(--delete)
    [ -n "${FR_RSYNC_OPTS:-}" ] && f+=($FR_RSYNC_OPTS)   # word splitting wanted
    mkdir -p -- "$(dirname -- "$dst")"   # parents are harmless; rsync needs them

    out=$(rsync "${f[@]}" --dry-run --itemize-changes -- "$src" "$dst") \
        || die "dry-run failed: $src -> $dst"
    if [ "$mode" = mirror ]; then
        n=$(_fr_count_changes "$out")
    else
        n=$(_fr_count_overwrites "$out")
    fi
    _fr_guard "$mode" "$n" "$dst" \
        || die "$n pending changes on $dst: nothing written (use --force)"

    [ "$mode" = mirror ] && d=" (--delete)" || d=""
    log "$mode: $src -> $dst$d"
    if ! rsync "${f[@]}" -- "$src" "$dst"; then
        rc=$?
        if [ "$rc" -eq 24 ] && [ -z "${FR_STRICT:-}" ]; then
            log "rsync: some files vanished during transfer, continuing"
        else
            die "rsync failed (exit $rc): $src -> $dst"
        fi
    fi
}

# _fr_guard MODE N DST: fails if N exceeds the MODE threshold. Missing or
# empty destination on mirror: nothing to lose, proceed.
_fr_guard() {
    local mode=$1 n=$2 dst=$3 max
    [ "$n" -eq 0 ] && return 0
    [ -n "${FR_FORCE:-}" ] && return 0
    if [ "$mode" = mirror ]; then
        if [ -z "$(ls -A -- "$dst" 2>/dev/null)" ]; then
            log "warning: empty destination $dst, proceeding"
            return 0
        fi
        max=${FR_MAX_CHANGES:-1000}
    else
        max=${FR_MAX_OVERWRITES:-100}
    fi
    [ "$n" -gt "$max" ] || return 0
    log "$n pending changes on $dst (> $max)"
    return 1
}

# _fr_count_changes OUT: all changes (files, symlinks, hardlinks, deletions).
_fr_count_changes() { awk '/^([<>]f|cL|h)/ || /^\*deleting/ {n++} END {print n+0}' <<<"$1"; }

# _fr_count_overwrites OUT: existing files rewritten (new ones are all '+').
_fr_count_overwrites() { awk '/^>f/ && !/\+\+\+\+\+\+\+\+\+/ {n++} END {print n+0}' <<<"$1"; }
