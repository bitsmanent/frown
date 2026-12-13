# example profile: template exercising every primitive. Edit the paths, run:
#   mkbkp run example --dest /tmp/backup

: "${DEST:?set DEST (or --dest PATH)}"
init
[ -d "$DEST" ] || die "missing destination: $DEST"

# additive copies: exact file, then the manual map
copy "$HOME/.bashrc" "$DEST/home/bashrc"
copy_map "${MAP:-$MKBKP_PROFILES/example.map}" "$DEST"

# command output, dated by design (retention is your policy)
capture "$DEST/info.$(date +%F).txt" 'uname -a'

# full tree, the only destructive primitive (--delete, threshold-guarded)
mirror "$HOME/documents" "$DEST/documents"

# postgres via the pg plugin, opt-in with PG_DB.
# PREFIX: "" (local) | "docker exec -u postgres CONTAINER" | "ssh host"
if [ -n "${PG_DB:-}" ]; then
    require pg
    dump_pg "$DEST/db/$PG_DB.dump" "$PG_DB" "${PG_PREFIX:-}"
fi

# composition: archive and upload only when the tools are present
if command -v zstd >/dev/null && command -v mega-put >/dev/null; then
    tar -C "$DEST" -cf - . | zstd -q | mega-put - "/backups/$(date +%F).tar.zst"
fi
