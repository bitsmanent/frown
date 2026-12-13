# mkbkp

Minimal backup: materialize files, trees and command output under a
destination `DEST`. Everything else (upload, encryption, retention, restore)
is composition: commands or plugins in profiles.

Bash 4.1+, Linux, GNU coreutils, rsync, flock. One profile per run.

## Layout

    lib/mkbkp.sh      library: functions only
    bin/mkbkp         orchestrator: list | run PROFILE [flags]; sources lib and profile
    plugins/          definition-only modules (require)
    profiles/         the profiles: the "config file" is a bash script sourced
                      by the runner, never executed directly
    test/smoke.sh     smoke test

## Usage

    mkbkp list
    mkbkp run PROFILE [--force] [--strict] [--resume]
                      [--max-changes N] [--max-overwrites N]
                      [--dest PATH] [--lock none|FILE] [--rsync-opts OPTS]

Profiles are data for the runner: they are sourced, not executed. Paths are
overridable by environment:

    mkbkp run example --dest /tmp/prova
    MKBKP_PROFILES=/my/profiles mkbkp run mine

## Primitives

    init                 shell options, traps, whole-run lock (MK_LOCK=none to disable)
    copy SRC DST         additive, never deletes. DST is always the exact target:
                         a directory source merges into DST (no implicit nesting)
    mirror SRC DST       content of SRC/ becomes content of DST/ (--delete)
    capture DST CMD      stdout of CMD -> DST (temp + atomic mv). CMD is evaluated
                         with eval in the current shell: it sees module functions
    copy_map FILE ROOT   manual .map: lines "source<TAB>relative-path" (# comments)
    require NAME         loads plugins/NAME.sh (definitions only, never operations)

## Configuration

MK_* variables are the contract; mkbkp flags are sugar that export them.
In profiles: `: "${MK_X:=default}"`. Point override with `MK_X=val mirror ...`
(the scope lasts for that call only).

    DEST               run destination
    MK_PROFILE         set by the runner; keys the default lock (one per profile)
    MK_LOCK            none | auto (default) | whole-run lock path
    MK_LOCK_WAIT       seconds to wait on the lock (default 10)
    MK_FORCE           bypass thresholds
    MK_MAX_CHANGES     change threshold for mirror (default 1000)
    MK_MAX_OVERWRITES  overwrite threshold for copy (default 100)
    MK_RESUME          --partial --append-verify on rsync
    MK_STRICT          rsync exit 24 becomes a fatal error
    MK_RSYNC_OPTS      extra rsync options (e.g. '-X -A', '--no-whole-file')
    MKBKP_LIB          library path
    MKBKP_PLUGINS      modules directory
    MKBKP_PROFILES     profiles directory

## Rules

Path and destination:

1. One `DEST` per run (convention); primitives work on subdirectories.
2. `DST` is always the exact target: no trailing-slash semantics, no
   `--relative` by default.
3. `copy` of a directory = content merge; `copy` of a file = exact path;
   file -> existing directory = error (no implicit nesting).

Destructiveness:

4. Only `mirror` uses `--delete`; `copy` and `capture` never delete.
5. Thresholds: `mirror` = all changes; `copy` = overwrites only;
   `capture` = none.
6. The check is pre-flight on the dry-run: when it triggers, nothing has
   been written. `MK_FORCE` is the only bypass.
7. No sentinel/marker/manifest: a missing or empty `DEST` on `mirror`
   proceeds with a log; protection from a "wrong DEST" is the threshold.
8. Anti-mixing = convention "one subdirectory, one owner (mirror XOR
   capture)" + threshold as the safety net. No static profile analysis.

Execution:

9. `capture` evaluates with `eval` in the current shell and writes via
   temp+rename; stdout is data, stderr is log.
10. The `capture` command is logged in full: secrets do not belong on the
    command line, but in `.pgpass`/env (profile policy).
11. rsync: exit 0 and 24 = ok (24 with a warning); anything else is fatal;
    `MK_STRICT` makes 24 fatal too.
12. `set -Eeuo pipefail` only in `init`, never on source of the library.

Structure:

13. `require` loads definition-only modules; profiles never source the
    library themselves: the runner sources lib and profile.
14. Multiple profiles = sequential processes (`mkbkp run a && mkbkp run b`);
    if they share a lock, children start with `MK_LOCK=none`.
15. Core/module boundary: anything naming a tool, a service or a DB goes to
    a module; generic filesystem/command things stay in the core. Modules
    stay generic: the specifics of the moment (DB lists, container names,
    paths) live in profiles.
16. Whole-run lock in `init`, keyed on the profile name (`MK_PROFILE`, set
    by the runner); race-free removal via double open + inode comparison
    (every acquirer retries on mismatch). A residue after SIGKILL is
    harmless: the next run removes it.
17. `MK_*` is the environment contract; CLI flags = sugar; point override
    with `MK_X=val function` (scoped in bash); profiles use
    `: "${MK_X:=default}"`.

Context:

18. Bash 4.1+, Linux, GNU coreutils/rsync/flock. No Windows.
19. Testing: `mkbkp run PROFILE --dest /tmp/prova`; profiles are sourced by
    the runner.
20. Redirections on `exec`-without-command are permanent for the shell:
    never attach `2>/dev/null` to a fd-opening `exec` (it would silence
    stderr for the whole run).

## Symlinks

Links are not sync targets (rsync `-a` preserves them inside trees). A manual
`.map` stays available to map physical files into a local directory;
recreating links is a restore phase, out of scope for this tool.

## Plugins

Plugins know the tool; profiles know the specifics of the moment. The pg
plugin (`plugins/pg.sh`) is the example:

    dump_pg DST DB [PREFIX]

wraps `pg_dump -Fc --no-owner --no-acl -d DB` and runs it via `capture`.
`PREFIX` decides where postgres runs — the plugin has no opinion about it:
empty = local host, `docker exec -u postgres immich_postgres` = inside the
container (pg_dump lives there, not on the host), `ssh host` = remote. The
same one-primitive pattern fits sqlite, redis, mysql dumps.

## Status

Implemented and verified: `bash test/smoke.sh` (22 checks, PASS) covers
copy/mirror/capture/copy_map, pre-flight thresholds with `--force`, the
whole-run lock with race-free removal, and `require`. The runner
(bin/mkbkp: list/run/flags/exit codes) is not covered by the smoke test;
`MK_RESUME` and `MK_RSYNC_OPTS` are untested paths.

`profiles/example.sh` + `example.map` are templates, not this machine's
backup. Write your own profile from the example before first real use;
the original profiles carried these machine specifics, to recreate:

- USB mount `/mnt/usb`; trees `$HOME/Documenti`, `$HOME/Foto`.
- Postgres: DB `immich` via `docker exec -u postgres immich_postgres`
  (verify container name and user).
- SQLite dumps (filebrowser, calibre-web) are not implemented yet: same
  pattern as `pg.sh` — `dump_sqlite DST SRC` running
  `sqlite3 "$SRC" ".backup OUT"` into a temp file + `mv`; never `cp` a live
  database file.
- Dated `capture` outputs accumulate by design: retention is profile
  policy (a hook), not implemented.
- Cron needs no external `flock`: the whole-run lock is in `init`.
- After any change: `bash test/smoke.sh`.

## Rejected alternatives

Decided during design; do not reopen without a new requirement:

- Manifest of actions: duplicates the profile, which already is the record.
- Sentinel/marker files: threshold + convention suffice; zero markers.
- Static profile analysis (anti-mixing): profiles are dynamic shell;
  "one subdirectory, one owner" + threshold instead.
- `each_row` generic list executor: single consumer (the `.map`), YAGNI.
- Docker plugin / `dcapture`: the `PREFIX` argument of `dump_pg` covers
  host, container and ssh.
- `--relative` (rsync -R): surprising destinations; targets stay explicit.
- Creating symlinks at backup time: links are a restore concern.
- Primitives in a `base.sh` plugin: the core is the always-loaded
  vocabulary; if it ever exceeds ~300 lines, split *files* (runtime +
  stdlib, both auto-sourced by the runner), never plugins.
