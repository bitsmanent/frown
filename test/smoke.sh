#!/usr/bin/env bash
# smoke test: bash test/smoke.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export FROWN_LIB="$here/lib/frown.sh"
export FROWN_PLUGINS="$here/plugins"
. "$FROWN_LIB"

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

# capture: data on stdout, no temp left, failed command cleaned up;
# shell-string and argv forms
capture "$DEST/cmd.txt" 'echo c'
[ "$(cat "$DEST/cmd.txt")" = c ] && ok capture || bad capture
[ -z "$(find "$DEST" -name '*.tmp.*')" ] && ok "capture leaves no temp" || bad "capture: temp left"
fails 'capture "$DEST/bad.txt" "false"' "capture: failed command"
not_has "$(find "$DEST" -name 'bad.txt.tmp.*' | head -1)" "failed capture: temp cleaned"
capture "$DEST/new/sub/cmd.txt" 'echo n'
[ "$(cat "$DEST/new/sub/cmd.txt")" = n ] && ok "capture creates parents" || bad "capture: parents"

# capture argv form: no eval, word boundaries preserved
capture "$DEST/argv.txt" printf '%s\n' 'a b' 'c d'
[ "$(cat "$DEST/argv.txt")" = "$(printf 'a b\nc d')" ] && ok "capture argv" || bad "capture argv"
capture "$DEST/pipe.txt" 'printf x | tr x y'
[ "$(cat "$DEST/pipe.txt")" = y ] && ok "capture shell string" || bad "capture shell string"
fails 'capture "$DEST/argvbad.txt" false extra' "capture argv: failed command"
not_has "$(find "$DEST" -name 'argvbad.txt.tmp.*' | head -1)" "capture argv: temp cleaned"
fails 'capture "$DEST/usage.txt"' "capture: missing command"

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
fails 'FR_MAX_CHANGES=2 mirror "$T/big" "$DEST/thr"' "mirror threshold"
[ "$(cat "$DEST/thr/old")" = old ] && ok "threshold: destination intact" || bad "threshold: modified"
[ -z "$(find "$DEST/thr" -name '[1-5]')" ] && ok "threshold: nothing written" || bad "threshold: files written"
works 'FR_FORCE=1 FR_MAX_CHANGES=2 mirror "$T/big" "$DEST/thr"' "threshold: --force"

# copy threshold: overwrites only
mkdir -p "$T/ow" "$DEST/ow"
for i in 1 2 3; do echo new$i > "$T/ow/f$i"; echo orig$i > "$DEST/ow/f$i"; done
fails 'FR_MAX_OVERWRITES=1 copy "$T/ow" "$DEST/ow"' "overwrite threshold"
[ "$(cat "$DEST/ow/f1")" = orig1 ] && ok "overwrites: untouched" || bad "overwrites: modified"
works 'FR_FORCE=1 copy "$T/ow" "$DEST/ow"' "overwrites: --force"

# lock: second run refused, no residue left behind
( _fr_start; sleep 2 ) &
pid=$!
sleep 0.2
fails 'FR_LOCK_WAIT=1 _fr_start' "lock: second run refused"
wait "$pid"
not_has "${XDG_RUNTIME_DIR:-/run/user/$UID}/frown.smoke.sh.lock" "lock: removed"

# use + definition-only module, idempotence, validation
works 'use pg; declare -F dump_pg >/dev/null' "use pg"
works 'use pg; use pg; declare -F dump_pg >/dev/null' "use idempotent"
fails 'use nosuchplugin' "use: missing plugin"
fails 'use ../evil' "use: invalid name"

# docker plugin: fake sudo/docker in PATH; invalid container rejected before sudo
mkdir -p "$T/fakebin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/fakebin/docker"
cat > "$T/fakebin/sudo" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$T/sudo.log"
EOF
chmod +x "$T/fakebin/docker" "$T/fakebin/sudo"
works "export PATH='$T/fakebin':\$PATH; use docker; docker_stop immich_server" \
    "docker plugin: stop"
if grep -qxF -- "-n $T/fakebin/docker stop immich_server" "$T/sudo.log"; then
    ok "docker plugin: stop invokes docker"
else
    bad "docker plugin: stop argv"
fi
: > "$T/sudo.log"
works "export PATH='$T/fakebin':\$PATH; use docker; docker_start immich_server" \
    "docker plugin: start"
if grep -qxF -- "-n $T/fakebin/docker start immich_server" "$T/sudo.log"; then
    ok "docker plugin: start invokes docker"
else
    bad "docker plugin: start argv"
fi
: > "$T/sudo.log"
fails "export PATH='$T/fakebin':\$PATH; use docker; docker_stop bad/name" \
    "docker plugin: invalid container"
[ ! -s "$T/sudo.log" ] && ok "docker plugin: invalid not invoked" \
    || bad "docker plugin: invalid invoked docker"

# stderr survives _fr_start (redirections on exec are permanent)
if { _fr_start; log "stderr-ok"; } 2>&1 | grep -q 'stderr-ok'; then
    ok "_fr_start: stderr intact"
else
    bad "_fr_start: stderr suppressed"
fi

# runner: list, run, flags, exit codes (bin/frown in a subprocess)
B="$here/bin/frown"
R=$T/rp; mkdir -p "$R"
printf 'mirror "$RUNNER_SRC" "$DEST/rtree"\n' > "$R/mirror.sh"
works "FROWN_PROFILES=$R $B list | grep -q '^mirror$'" "runner: list"

# invocation through a symlink resolves the real tree (default profiles)
ln -sf "$B" "$T/frown-link"
mkdir -p "$T/xdg/frown/profiles"
printf ':\n' > "$T/xdg/frown/profiles/viasymlink.sh"
works "env -u FROWN_LIB -u FROWN_PROFILES XDG_CONFIG_HOME=$T/xdg $T/frown-link list | grep -q '^viasymlink$'" \
    "runner: via symlink"

# samples are documentation, never listed as profiles
if env -u FROWN_PROFILES XDG_CONFIG_HOME="$T/xdg" "$B" list | grep -q sample-profile; then
    bad "samples: listed as profiles"
else
    ok "samples: not listed as profiles"
fi

# search path: first match wins, shadowed name listed once
mkdir -p "$T/lp" "$T/lp2" "$T/lplug" "$T/ld"
printf 'capture "$DEST/marker.txt" "echo local"\n' > "$T/lp/mine.sh"
printf 'capture "$DEST/marker.txt" "echo shadowed"\n' > "$T/lp2/mine.sh"
works "FROWN_PROFILES='$T/lp:$T/lp2' DEST=$T/ld $B run mine" \
    "search path: first profile wins"
has "$T/ld/marker.txt" "search path: local effect"
[ "$(cat "$T/ld/marker.txt")" = local ] && ok "search path: shadowed profile not run" \
    || bad "search path: shadowed profile ran"
n=$(FROWN_PROFILES="$T/lp:$T/lp2" "$B" list)
[ "$n" = mine ] && ok "list: shadowed name shown once" || bad "list: dedup ($n)"
printf 'dump_test() { TEST_LOCAL=1; }\n' > "$T/lplug/testplug.sh"
printf 'dump_pg() { PG_LOCAL=1; }\n' > "$T/lplug/pg.sh"
works "( FROWN_PLUGINS='$T/lplug:$here/plugins'; use testplug; dump_test; [ -n \"\${TEST_LOCAL:-}\" ] )" \
    "search path: local-only plugin"
works "( FROWN_PLUGINS='$T/lplug:$here/plugins'; use pg; dump_pg; [ -n \"\${PG_LOCAL:-}\" ] )" \
    "search path: local plugin shadows distro"
mkdir -p "$T/rsrc"; echo a > "$T/rsrc/a"
works "FROWN_PROFILES=$R RUNNER_SRC=$T/rsrc DEST=$T/rdest $B run mirror" "runner: run"
has "$T/rdest/rtree/a" "runner: run effect"
# flag plumbing: --max-changes trips the pre-flight, --force bypasses it
for i in 1 2 3 4 5; do touch "$T/rdest/rtree/$i"; done
echo b > "$T/rsrc/b"
fails "FROWN_PROFILES=$R RUNNER_SRC=$T/rsrc DEST=$T/rdest $B run mirror --max-changes 2" \
    "runner: --max-changes"
[ "$(cat "$T/rdest/rtree/a")" = a ] && ok "runner: threshold nothing written" \
    || bad "runner: threshold modified"
works "FROWN_PROFILES=$R RUNNER_SRC=$T/rsrc DEST=$T/rdest $B run mirror --force" \
    "runner: --force"
not_has "$T/rdest/rtree/1" "runner: --force applied --delete"
fails "$B run nosuch" "runner: unknown profile"
fails "$B run mirror --bogus" "runner: unknown option"
fails "$B run mirror --dest $T/x" "runner: --dest removed"
fails "$B" "runner: usage on no arguments"

if [ $fail -eq 0 ]; then echo "SMOKE: PASS"; else echo "SMOKE: FAIL"; exit 1; fi
