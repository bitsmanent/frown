# frown

Minimal backup: materialize files, trees and command output under a
destination `DEST`. Everything else (upload, encryption, retention, restore)
is composition: commands or plugins in profiles.

Bash 4.1+, Linux, GNU coreutils, rsync, flock. One profile per run.

## Layout

    lib/frown.sh      library: functions only
    bin/frown         orchestrator: list | run PROFILE [flags]; sources lib,
                      starts the run, sources profile
    plugins/          definition-only modules (use)
    plugins/docker.sh docker_stop/docker_start (sudoers policy, see Privileges)
    samples/          documentation: profile template + .map, never auto-loaded
    test/smoke.sh     smoke test

Your profiles are flat bash scripts sourced by the runner, never executed
directly, and live under `~/.config/frown/profiles/` (or `$XDG_CONFIG_HOME`).
The runner owns the lifecycle (strict mode, traps, whole-run lock); a
profile sets its own variables and calls primitives at top level.

## Usage

    frown list
    frown run PROFILE [--force] [--strict] [--resume]
                      [--max-changes N] [--max-overwrites N]
                      [--lock none|FILE] [--rsync-opts OPTS]

The distribution ships no runnable profiles, only samples to copy. Local
profiles and plugins live under `~/.config/frown/` (or `$XDG_CONFIG_HOME`);
plugins shadow the distribution ones:

    mkdir -p ~/.config/frown/profiles
    cp samples/sample-profile.sh ~/.config/frown/profiles/mine.sh
    cp samples/sample.map ~/.config/frown/profiles/sample.map
    $EDITOR ~/.config/frown/profiles/mine.sh   # paths, DEST and .map
    DEST=/tmp/backup frown run mine            # env overrides the profile default
    FROWN_PROFILES=/my/profiles frown run mine

## Primitives

    copy SRC DST         additive, never deletes. DST is always the exact target:
                         a directory source merges into DST (no implicit nesting)
    mirror SRC DST       content of SRC/ becomes content of DST/ (--delete)
    capture DST CMD...   stdout of the command -> DST (temp + atomic mv;
                         missing parents created). One CMD argument is eval'd
                         in the current shell (shell syntax, module functions);
                         several arguments run directly as argv, word
                         boundaries intact: capture "$dst" pg_dump -Fc -d "$db"
    copy_map FILE ROOT   manual .map: lines "source<TAB>relative-path" (# comments)
    use NAME             loads NAME.sh from FROWN_PLUGINS (definition-only,
                         never operations), once per process; resolves first
                         match in FROWN_PLUGINS and validates NAME

The runner calls `_fr_start` (shell options, traps, whole-run lock) before
sourcing the profile; profiles never call it.

## Configuration

FR_* variables are the contract; frown flags are sugar that export them.
Operation variables can be defaulted in profiles: `: "${FR_X:=default}"`.
Runner variables (`FR_LOCK`, `FR_LOCK_WAIT`, `FR_PROFILE`, `FR_PROFILE_DIR`)
are owned by the runner: set them with flags or the environment, not in a
profile, because the lock is taken before the profile is sourced. Point
override with `FR_X=val mirror ...` (the scope lasts for that call only).

    FR_PROFILE         set by the runner; keys the default lock (one per profile)
    FR_PROFILE_DIR     set by the runner; directory the profile was loaded from
    FR_LOCK            runner-level: none | auto (default) | whole-run lock path
    FR_LOCK_WAIT       runner-level: seconds to wait on the lock (default 10)
    FR_FORCE           bypass thresholds
    FR_MAX_CHANGES     change threshold for mirror (default 1000)
    FR_MAX_OVERWRITES  overwrite threshold for copy (default 100)
    FR_RESUME          --partial --append-verify on rsync
    FR_STRICT          rsync exit 24 becomes a fatal error
    FR_RSYNC_OPTS      extra rsync options (e.g. '-X -A', '--no-whole-file')
    FROWN_LIB          library path
    FROWN_PLUGINS      colon-separated module search path
                       (default ~/.config/frown/plugins:$distro)
    FROWN_PROFILES     colon-separated profile search path
                       (default ~/.config/frown/profiles)

`DEST` is not a runner variable: it is a profile/environment convention.
The sample sets `: "${DEST:=...}"`, so the environment wins.

Search paths resolve like PATH: the first existing match wins. Plugins
under `~/.config/frown/plugins` shadow the same-named distribution ones;
profiles come only from `FROWN_PROFILES`. `run` logs the resolved path and
`list` shows the effective view (a shadowed name appears once).
Distribution files are read-only by design: local overrides go to
`~/.config/frown/{profiles,plugins}`, never into the install tree.

## Rules

Path and destination:

1. One destination per run (convention); primitives work on subdirectories.
2. `DST` is always the exact target: no trailing-slash semantics, no
   `--relative` by default. Missing parents of `DST` are created by the
   primitives, not by profiles.
3. `copy` of a directory = content merge; `copy` of a file = exact path;
   file -> existing directory = error (no implicit nesting).

Destructiveness:

4. Only `mirror` uses `--delete`; `copy` and `capture` never delete.
5. Thresholds: `mirror` = all changes; `copy` = overwrites only;
   `capture` = none.
6. The check is pre-flight on the dry-run: when it triggers, no existing
   file is touched (parent directories newly created for `DST` may remain).
   `FR_FORCE` is the only bypass.
7. No sentinel/marker/manifest: a missing or empty destination on `mirror`
   proceeds with a log; protection from a "wrong destination" is the threshold.
8. Anti-mixing = convention "one subdirectory, one owner (mirror XOR
   capture)" + threshold as the safety net. No static profile analysis.

Execution:

9. `capture` writes via temp+rename; stdout is data, stderr is log. A single
   CMD is evaluated with `eval` in the current shell; several arguments run
   as argv without eval (no re-splitting, quoting preserved).
10. The `capture` command is logged in full: secrets do not belong on the
    command line, but in `.pgpass`/env (profile policy).
11. rsync: exit 0 and 24 = ok (24 with a warning); anything else is fatal;
    `FR_STRICT` makes 24 fatal too.
12. `set -Eeuo pipefail` only in `_fr_start` (runner), never on source of
    the library.

Structure:

13. `use` loads definition-only modules once per process and validates the
    name; profiles never source the library themselves: the runner sources
    lib, starts the run, then sources the profile.
14. Multiple profiles = sequential processes (`frown run a && frown run b`);
    if they share a lock, children start with `FR_LOCK=none`.
15. Core/module boundary: anything naming a tool, a service or a DB goes to
    a module; generic filesystem/command things stay in the core. Modules
    stay generic: the specifics of the moment (DB lists, container names,
    paths) live in profiles.
16. Whole-run lock in `_fr_start` (runner), keyed on the profile name
    (`FR_PROFILE`, set by the runner); race-free removal via double open +
    inode comparison (every acquirer retries on mismatch). A residue after
    SIGKILL is harmless: the next run removes it.
17. `FR_*` is the environment contract; CLI flags = sugar; point override
    with `FR_X=val function` (scoped in bash); profiles use
    `: "${FR_X:=default}"` for operation variables. Runner variables stay
    runner-level.

Context:

18. Bash 4.1+, Linux, GNU coreutils/rsync/flock. No Windows.
19. Testing: `DEST=/tmp/backup frown run PROFILE`; profiles are sourced by
    the runner.
20. Redirections on `exec`-without-command are permanent for the shell:
    never attach `2>/dev/null` to a fd-opening `exec` (it would silence
    stderr for the whole run).

## Profile conventions

- Profiles are flat: variables, then primitive calls. The runner sources
  the file after `_fr_start`; there is no entrypoint function to define.
- `DEST` is your convention, not a runner variable: set a default in the
  profile (`: "${DEST:=...}"`) or export it in the environment. The runner
  never reads, checks or creates it.
- One subdirectory, one owner: for each target tree decide whether it is
  a `mirror` (the source owns the content) or a landing area for `copy`
  and `capture`. Mixing them on the same path is the one real hazard:
  the next `mirror --delete` erases what the additive primitives wrote.
  The threshold is the safety net, not a substitute for the convention.
- Dated `capture` outputs land in their own subdirectory and accumulate;
  retention is profile policy.
- Keep operations inside the primitives: a bare rsync/tar in a profile
  bypasses the dry-run thresholds and the logging.
- Scope a one-off setting to a single call: `FR_MAX_CHANGES=5 mirror ...`.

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

The docker plugin (`plugins/docker.sh`) knows only the `docker` CLI:

    docker_stop CONTAINER
    docker_start CONTAINER

Both validate the container name and run `sudo -n <docker> stop|start
CONTAINER` (no `sudo` in profiles). The container list, stop/start order and
when to do it live in the profile.

## Privileges

The core and profiles run as the invoking user. Operations that need root are
kept in plugin functions and authorized by a **root-owned** policy, never by
the profile itself. Docker needs root and polkit does not cover it, so the
policy is a sudoers allowlist with exact commands, e.g.
`/etc/sudoers.d/frown` (mode 0440, edit with `visudo -f`):

    claudio ALL=(root) NOPASSWD: /usr/bin/docker stop immich_server, /usr/bin/docker start immich_server

List every container and verb you allow, and use the exact `docker` path from
`command -v docker` (usually `/usr/bin/docker`). Do not allow a broad command
like `/usr/bin/docker` or `docker *`: that is equivalent to root. Adding the
user to the `docker` group is root-equivalent too. A broad
`claudio ALL=(ALL) NOPASSWD: ALL` also works (simple for an admin) but does not
restrict commands or containers; the security boundary is then the user
account itself. `sudo -n` fails immediately when NOPASSWD is not available,
instead of waiting for a password without a tty.

Validation inside the plugin is only UX/defense in depth: plugins are
user-writable. The security boundary is the root-owned sudoers rule.

## Status

Implemented and verified: `bash test/smoke.sh` (PASS) covers
copy/mirror/capture/copy_map, pre-flight thresholds with `--force`, the
whole-run lock with race-free removal, `use` (loading, idempotence, invalid
names, missing plugins), the docker plugin with a fake `sudo`/`docker`, the
search-path resolution (first match wins, list dedup, samples never listed),
and the runner (bin/frown: list/run/flags/exit codes, runner-owned lifecycle,
`--dest` removal, also through a symlink).
`FR_RESUME` and `FR_RSYNC_OPTS` are untested paths.

`samples/sample-profile.sh` + `samples/sample.map` are documentation, not
runnable profiles: copy them under `~/.config/frown/profiles/` before use.
They are templates, not this machine's backup. Write your own profile from
the sample before first real use; the original profiles carried these
machine specifics, to recreate:

- USB mount `/mnt/usb`; trees `$HOME/Documenti`, `$HOME/Foto`.
- Postgres: DB `immich` via `docker exec -u postgres immich_postgres`;
  `pg_dump` is already present in the container (verified). The plugin
  itself is generic: DB list and prefix belong in the profile.
- Dated `capture` outputs accumulate by design: retention is profile
  policy (a hook), not implemented.
- Cron needs no external `flock`: the whole-run lock is in `_fr_start`.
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
- Callback profiles (`profile_main`) or lifecycle markers in the profile
  (`init`, `start_commands`): mixing execution models leaves two ways to
  run operations, and enforcing one requires a runtime guard. Profiles
  stay flat; the runner owns the lifecycle.
- `--dest` flag: `DEST` belongs to the profile/environment; the runner
  stays stateless about destinations.
- Creating symlinks at backup time: links are a restore concern.
- `prune` retention helper: `capture` outputs are generated artifacts, not
  source content; whether to keep history (dated names, accumulate) or not
  (fixed name, last-only) and when to clean up is profile policy — the
  user composes it (`ls | tail | xargs rm`, find, or an external rotator).
  Never a second destructive primitive in the core.
- Primitives in a `base.sh` plugin: the core is the always-loaded
  vocabulary; if it ever exceeds ~300 lines, split *files* (runtime +
  stdlib, both auto-sourced by the runner), never plugins.

## Origin

This project was designed and implemented with LLM-assisted programming:
an AI coding agent wrote the code and documentation under human direction
and review.
