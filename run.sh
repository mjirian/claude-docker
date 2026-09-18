#!/usr/bin/env bash
# Launch Claude Code in a sandboxed container.
#
# What's isolated:
#   - Only $PROJECT_DIR is mounted in, at /workspace. Your home directory,
#     ~/.ssh, ~/.aws, ~/.config, etc. are never visible to the container.
#   - Claude Code's own state (OAuth session, history) lives in a named
#     Docker volume, separate from your host ~/.claude — so a host login
#     never leaks in, and container login never leaks out. NOTE: this only
#     fully persists because the Dockerfile sets CLAUDE_CONFIG_DIR to the
#     volume-backed .claude dir. Without it, the OAuth token would persist
#     but the account link + onboarding flag (normally ~/.claude.json, which
#     sits ABOVE this mount) would be lost each run, forcing a re-login.
#   - A few things ARE brought in read-only, deliberately (see the optional
#     mounts section below): your global CLAUDE.md and your memory/ notes.
#     Neither carries credentials — everything else in ~/.claude (auth
#     tokens, MCP server configs with API keys, hooks) stays out.
#
# Auth: this uses your Claude subscription (Pro/Max), not an API key.
# First run, log in inside the container with `/login` (Claude Code will
# print a URL — open it in any browser, on any device, and paste back the
# code). Both the token and the account record are then cached in the
# claude-sandbox-state volume (see CLAUDE_CONFIG_DIR note above), so you
# won't need to log in again on subsequent runs.
#
# Usage:
#   ./run.sh /path/to/project

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="claude-sandbox"

PROJECT_DIR="${1:-$(pwd)}"
if [[ ! -d "$PROJECT_DIR" ]]; then
    echo "error: project dir not found: $PROJECT_DIR" >&2
    exit 1
fi
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
shift || true

docker build \
    --build-arg USER_UID="$(id -u)" \
    --build-arg USER_GID="$(id -g)" \
    -t "$IMAGE_NAME" \
    "$SCRIPT_DIR" >/dev/null

echo "-> sandboxed project dir: $PROJECT_DIR"

# ── Optional read-only mounts ────────────────────────────────────────────
# Extra host paths to expose inside the sandbox. Each is guarded below, so a
# path that doesn't exist is skipped with a note rather than failing the run.
# To map your own, add a HOST_* var here and a matching block to EXTRA_MOUNTS,
# following the pattern:
#
#     -v "<host path>:<container path>:ro"
#
# Container paths live under /home/claude (the in-container user is "claude",
# regardless of your host username). Keep :ro unless the container genuinely
# needs to write — these are meant to bring context IN, not carry state out.
#
# Each default below can be overridden with an env var, so you can point them
# at your machine without editing this file, e.g.:
#
#     CLAUDE_SANDBOX_MEMORY_DIR=~/.claude/projects/-home-you-code-app/memory ./run.sh
#
# NOTE: the memory dir is the one path you MUST set for your machine. Claude
# Code slugs each project dir by replacing "/" with "-", so the folder is
# named after wherever *your* notes live. Set CLAUDE_SANDBOX_MEMORY_DIR (or
# edit the placeholder below) to match — otherwise it is simply skipped.
HOST_CLAUDE_MD="${CLAUDE_SANDBOX_CLAUDE_MD:-${HOME}/.claude/CLAUDE.md}"
HOST_MEMORY_DIR="${CLAUDE_SANDBOX_MEMORY_DIR:-${HOME}/.claude/projects/-home-USER-code-PROJECT/memory}"
HOST_SCREENSHOTS_DIR="${CLAUDE_SANDBOX_SCREENSHOTS_DIR:-${HOME}/Pictures/Screenshots}"

EXTRA_MOUNTS=()
if [[ -f "$HOST_CLAUDE_MD" ]]; then
    EXTRA_MOUNTS+=(-v "${HOST_CLAUDE_MD}:/home/claude/.claude/CLAUDE.md:ro")
else
    echo "note: ${HOST_CLAUDE_MD} not found, skipping" >&2
fi
if [[ -d "$HOST_MEMORY_DIR" ]]; then
    EXTRA_MOUNTS+=(-v "${HOST_MEMORY_DIR}:/home/claude/.claude/projects/-workspace/memory:ro")
else
    echo "note: ${HOST_MEMORY_DIR} not found, skipping" >&2
fi
if [[ -d "$HOST_SCREENSHOTS_DIR" ]]; then
    EXTRA_MOUNTS+=(-v "${HOST_SCREENSHOTS_DIR}:/home/claude/Screenshots:ro")
else
    echo "note: ${HOST_SCREENSHOTS_DIR} not found, skipping" >&2
fi


docker run --rm -it \
    --name "claude-sandbox-$$" \
    --network bridge \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --pids-limit 512 \
    -v "${PROJECT_DIR}:/workspace" \
    -v "claude-sandbox-state:/home/claude/.claude" \
    "${EXTRA_MOUNTS[@]}" \
    "$IMAGE_NAME" "$@"
