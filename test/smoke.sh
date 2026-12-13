#!/usr/bin/env bash
# smoke test: bash test/smoke.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export MKBKP_LIB="$here/lib/mkbkp.sh"
export MKBKP_PLUGINS="$here/plugins"
export MKBKP_PROFILES="$here/profiles"
. "$MKBKP_LIB"

fail=0
ok()   { echo "ok: $*"; }
bad()  { echo "FAIL: $*"; fail=1; }
fails()  { if (eval "$1") >/dev/null 2>&1; then bad "$2: should have failed"; else ok "$2"; fi; }
works()  { if (eval "$1") >/dev/null 2>&1; then ok "$2"; else bad "$2: failed"; fi; }
has()    { if [ -e "$1" ]; then ok "$2"; else bad "$2"; fi; }
not_has(){ if [ -e "$1" ]; then bad "$2"; else ok "$2"; fi; }

DEST=$T/dest
mkdir -p "$DEST"

# copy: exact file, dir = merge, file->dir = error
echo a > "$T/a.txt"
copy "$T/a.txt" "$DEST/home/a.txt"
[ "$(cat "$DEST/home/a.txt")" = a ] && ok "copy file" || bad "copy file"

mkdir -p "$T/d/sub"; echo b > "$T/d/sub/b"
copy "$T/d" "$DEST/dir"
has "$DEST/dir/sub/b" "copy dir merge"
fails 'copy "$T/a.txt" "$DEST/dir"' "copy file->existing dir"

# capture: data on stdout, no temp left, failed command cleaned up
capture "$DEST/cmd.txt" 'echo c'
[ "$(cat "$DEST/cmd.txt")" = c ] && ok capture || bad capture
[ -z "$(find "$DEST" -name '*.tmp.*')" ] && ok "capture leaves no temp" || bad "capture: temp left"
fails 'capture "$DEST/bad.txt" "false"' "capture: failed command"
not_has "$(find "$DEST" -name 'bad.txt.tmp.*' | head -1)" "failed capture: temp cleaned"

# copy_map
printf '%s\t%s\n' "$T/d/sub/b" home/sub/b > "$T/t.map"
copy_map "$T/t.map" "$DEST"
has "$DEST/home/sub/b" "copy_map"

# mirror: adds, updates, deletes; missing source = error
mkdir -p "$T/m"; echo x > "$T/m/x"
mirror "$T/m" "$DEST/mirror"
has "$DEST/mirror/x" mirror
echo y > "$DEST/mirror/y"; echo x2 > "$T/m/x"
mirror "$T/m" "$DEST/mirror"
[ ! -e "$DEST/mirror/y" ] && [ "$(cat "$DEST/mirror/x")" = x2 ] \
    && ok "mirror --delete" || bad "mirror --delete"
fails 'mirror "$T/missing" "$DEST/mirror"' "mirror: missing source"

# mirror threshold: dry-run aborts without touching anything
mkdir -p "$DEST/thr"; echo old > "$DEST/thr/old"
mkdir -p "$T/big"; touch "$T/big"/{1..5}
fails 'MK_MAX_CHANGES=2 mirror "$T/big" "$DEST/thr"' "mirror threshold"
[ "$(cat "$DEST/thr/old")" = old ] && ok "threshold: destination intact" || bad "threshold: modified"
[ -z "$(find "$DEST/thr" -name '[1-5]')" ] && ok "threshold: nothing written" || bad "threshold: files written"
works 'MK_FORCE=1 MK_MAX_CHANGES=2 mirror "$T/big" "$DEST/thr"' "threshold: --force"

# copy threshold: overwrites only
mkdir -p "$T/ow" "$DEST/ow"
for i in 1 2 3; do echo new$i > "$T/ow/f$i"; echo orig$i > "$DEST/ow/f$i"; done
fails 'MK_MAX_OVERWRITES=1 copy "$T/ow" "$DEST/ow"' "overwrite threshold"
[ "$(cat "$DEST/ow/f1")" = orig1 ] && ok "overwrites: untouched" || bad "overwrites: modified"
works 'MK_FORCE=1 copy "$T/ow" "$DEST/ow"' "overwrites: --force"

# lock: second run refused, no residue left behind
( init; sleep 2 ) &
pid=$!
sleep 0.2
fails 'MK_LOCK_WAIT=1 init' "lock: second run refused"
wait "$pid"
not_has "${XDG_RUNTIME_DIR:-/run/user/$UID}/mkbkp.smoke.sh.lock" "lock: removed"

# require + definition-only module
works 'require pg; declare -F dump_pg >/dev/null' "require pg"

# stderr survives init (redirections on exec are permanent)
if { init; log "stderr-ok"; } 2>&1 | grep -q 'stderr-ok'; then
    ok "init: stderr intact"
else
    bad "init: stderr suppressed"
fi

if [ $fail -eq 0 ]; then echo "SMOKE: PASS"; else echo "SMOKE: FAIL"; exit 1; fi
