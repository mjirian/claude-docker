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
- brings in a short, credential-free allowlist of extras read-only (your
  global `CLAUDE.md`, memory notes, screenshots) — see below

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

## Customizing what gets mounted in

The bottom of `run.sh` defines a few **optional, read-only** host paths to
expose inside the sandbox. Each is guarded — a path that doesn't exist is just
skipped with a note. You can override any of them with an env var instead of
editing the script:

| Env var                          | Default                                      | Purpose                        |
| -------------------------------- | -------------------------------------------- | ------------------------------ |
| `CLAUDE_SANDBOX_CLAUDE_MD`       | `~/.claude/CLAUDE.md`                         | your global instructions       |
| `CLAUDE_SANDBOX_MEMORY_DIR`      | *(placeholder — must be set, see below)*      | your memory notes              |
| `CLAUDE_SANDBOX_SCREENSHOTS_DIR` | `~/Pictures/Screenshots`                      | screenshots for Claude to read |

**You must set the memory dir for your machine.** Claude Code names each
project's state folder by slugging its path (every `/` becomes `-`), so the
folder is named after wherever your notes actually live. Find yours under
`~/.claude/projects/` and point the var at its `memory` subdir:

```sh
CLAUDE_SANDBOX_MEMORY_DIR=~/.claude/projects/-home-you-code-app/memory \
  ./run.sh ~/code/app
```

To add another mount, follow the pattern in `run.sh`: define a `HOST_*` var and
append `-v "<host path>:<container path>:ro"` to `EXTRA_MOUNTS`. Container paths
live under `/home/claude` (the in-container user is always `claude`, regardless
of your host username). Keep mounts `:ro` unless the container genuinely needs
to write.

## Updating Claude Code

The in-container auto-updater is disabled (the global npm dir is root-owned).
To bump the version, rebuild the image — `run.sh` rebuilds on every run, so a
`docker build --no-cache` or simply pulling a newer base pulls the latest
`@anthropic-ai/claude-code`.

## Notes

- **Memory is read-only** inside the sandbox, so memory writes made during a
  container session are not persisted back to your host notes. This is
  intentional (the container can't pollute your host state). If you'd rather
  the sandbox keep its own persistent memory, swap the `:ro` memory mount for a
  named volume.
- File ownership: `run.sh` passes your host UID/GID as build args, so files
  Claude creates in the project come out owned by you, not root.
