# claude-docker

Run [Claude Code](https://claude.com/claude-code) inside a locked-down Docker
container. Only the project you point it at is visible to the container — your
home directory, SSH keys, AWS credentials, and the rest of `~/.claude` stay on
the host and never enter the sandbox.

## Why

Claude Code normally runs with your full user environment. This wrapper puts it
in a container that:

- mounts **only** the target project dir (at `/workspace`)
- runs as a non-root user with `--cap-drop ALL` and `no-new-privileges`
- keeps its login/session/history in a dedicated host dir, `~/.claude-sandbox`,
  isolated from your host `~/.claude`
- brings in a short allowlist of extras: your global `CLAUDE.md` and screenshots
  (read-only), and your memory notes (writable) — see below
- optionally passes in one credential, a GitHub token you create for it

## Prerequisites

- Docker installed and running
- Your user in the `docker` group (or run via `sudo`)
- A Claude Pro/Max subscription (auth uses your subscription, not an API key)

## Usage

```sh
./run.sh /path/to/your/project
```

With no argument it sandboxes the current directory.

**First run:** inside the container, run `/login`. Claude Code prints a URL —
open it in any browser, paste the code back. The session is cached in
`~/.claude-sandbox` on the host, so you only do this once. Because it's a plain
host directory (not a Docker volume), `docker volume rm/prune` can't wipe your
login or session history, and you can back it up like any other dir.

Any extra arguments are passed straight through to `claude`:

```sh
./run.sh ~/code/app --model opus
```

## GitHub access (optional)

`run.sh` can pass a GitHub token into the container for HTTPS `git` and `gh`.
SSH keys and the SSH agent stay on the host.

1. Create a fine-grained token on GitHub. Set **Resource owner** to the
   organization that owns the repos, choose **Only select repositories**, and
   set an expiry. Grant read-only **Contents**, **Pull requests** and
   **Actions**. The organization may need to approve it.
2. Save it where only you can read it. Paste the token, press Enter, then
   Ctrl-D:

   ```sh
   install -d -m 700 ~/.config/claude-sandbox
   (umask 077; cat > ~/.config/claude-sandbox/github-token)
   chmod 600 ~/.config/claude-sandbox/github-token
   ```

`git@github.com:` and `ssh://git@github.com/` remotes are rewritten to HTTPS
inside the container only; your repo config isn't changed. Custom host aliases
from `~/.ssh/config` aren't rewritten. Without the token file, `run.sh` prints a
note and starts without GitHub access.

Claude can read the token, so keep it read-only and limited to the repos you
need. Commit and push from the host.

If a project pulls private dependencies from other GitHub repos, add those repos
to the token too, with read-only **Contents**.

## Nix

The image includes Nix with flakes enabled, so projects with a `flake.nix` can
use their own toolchain:

```sh
nix develop -c <command>
```

Packages are kept in a Docker volume, `claude-sandbox-nix`, so they are only
downloaded once. The host's `/nix` is not used or mounted. The volume is shared
by all sandbox sessions and holds nothing that can't be downloaded again.

Docker fills the volume from the image only when the volume is empty. If `nix`
is missing or broken after a rebuild, close all sandbox sessions, delete the
volume and relaunch:

```sh
docker volume rm claude-sandbox-nix
```

Nix needs your host UID to be 1000, because the store is owned by that user.

## Customizing what gets mounted in

`run.sh` defines a few optional host paths to expose inside the sandbox. A path
that doesn't exist is skipped with a note. To change one, edit its variable in
`run.sh`:

| Variable               | Default                                                          | Access    | Purpose                        |
| ---------------------- | ---------------------------------------------------------------- | --------- | ------------------------------ |
| `HOST_CLAUDE_MD`       | `~/.claude/CLAUDE.md`                                            | read-only | your global instructions       |
| `HOST_MEMORY_DIR`      | `~/.claude/projects/-home-marc-Documents-Experimental/memory`    | writable  | your memory notes              |
| `HOST_SCREENSHOTS_DIR` | `~/Pictures/Screenshots`                                         | read-only | screenshots for Claude to read |

**Set `HOST_MEMORY_DIR` for your machine.** Claude Code names each project's
state folder by slugging its path (every `/` becomes `-`), so the folder is
named after wherever your notes live. Find yours under `~/.claude/projects/` and
use its `memory` subdirectory.

To add another mount, follow the pattern in `run.sh`: define a `HOST_*` variable
and append `-v "<host path>:<container path>:ro"` to `EXTRA_MOUNTS`. Container
paths live under `/home/claude`, regardless of your host username. Keep mounts
`:ro` unless the container needs to write.

## Updating Claude Code

The in-container auto-updater is disabled (the global npm dir is root-owned).
`run.sh` builds the image on every launch but reuses Docker's cache, so the
Claude Code version stays the same until you force a clean build:

```sh
./run.sh --rebuild /path/to/your/project
```

## Notes

- **Memory is writable** inside the sandbox, so notes Claude saves or changes
  there are written to your host memory directory. To prevent that, add `:ro` to
  the memory mount in `run.sh`.
- **The project directory is writable, including `.git`.** The container could
  change git hooks or config that later run on your host.
- **Process limit:** `run.sh` sets `--pids-limit 512`. If a large build or test
  run fails with "Resource temporarily unavailable", raise it.
- File ownership: `run.sh` runs the container with your host UID, so files Claude
  creates in the project are owned by you, not root.
