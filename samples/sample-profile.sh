# sample profile: template exercising every primitive. It is documentation,
# not a runnable profile: copy it under ~/.config/frown/profiles/, edit the
# paths, then:
#   frown run mine
# The runner takes the lock and enables strict mode; the profile only sets
# its own variables and calls primitives.

: "${DEST:=/mnt/usb/backup}"   # env wins; edit this default
[ -d "$DEST" ] || die "missing destination: $DEST (create it or edit DEST)"

# additive copies: exact file, then the manual map
copy "$HOME/.bashrc" "$DEST/home/bashrc"
copy_map "${MAP:-$FR_PROFILE_DIR/sample.map}" "$DEST"

# command output, dated by design (retention is your policy)
capture "$DEST/info.$(date +%F).txt" 'uname -a'

# full tree, the only destructive primitive (--delete, threshold-guarded)
mirror "$HOME/documents" "$DEST/documents"

# postgres via the pg plugin, opt-in with PG_DB.
# PREFIX: "" (local) | "docker exec -u postgres CONTAINER" | "ssh host"
if [ -n "${PG_DB:-}" ]; then
    use pg
    dump_pg "$DEST/db/$PG_DB.dump" "$PG_DB" "${PG_PREFIX:-}"
fi

# privileged container control via the docker plugin (opt-in; see README
# "Privileges"). Stop before the backup and start after it in a real profile;
# the container list and ordering belong here, not in the plugin.
# if [ -n "${IMMICH_CONTAINERS:-}" ]; then
#     use docker
#     for c in $IMMICH_CONTAINERS; do docker_stop "$c"; done
#     for c in $IMMICH_CONTAINERS; do docker_start "$c"; done
# fi

# composition: archive and upload only when the tools are present
if command -v zstd >/dev/null && command -v mega-put >/dev/null; then
    tar -C "$DEST" -cf - . | zstd -q | mega-put - "/backups/$(date +%F).tar.zst"
fi
