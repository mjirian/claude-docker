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
#   - Two things ARE brought in read-only, deliberately: your global
#     CLAUDE.md and your memory/ notes. Neither carries credentials —
#     everything else in ~/.claude (auth tokens, MCP server configs with
#     API keys, hooks) stays out.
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

# Read-only extras: global CLAUDE.md and this host's memory notes. The
# memory dir is keyed to *this* project (Experimental) since that's where
# it happens to live, but its content (role, feedback, general context)
# isn't specific to it. Mounted at the path Claude Code expects for a
# /workspace cwd (project dirs are slugged by replacing "/" with "-").
HOST_CLAUDE_MD="${HOME}/.claude/CLAUDE.md"
HOST_MEMORY_DIR="${HOME}/.claude/projects/-home-marc-Documents-Experimental/memory"
HOST_SCREENSHOTS_DIR="${HOME}/Pictures/Screenshots"

EXTRA_MOUNTS=()
if [[ -f "$HOST_CLAUDE_MD" ]]; then
    EXTRA_MOUNTS+=(-v "${HOST_CLAUDE_MD}:/home/claude/.claude/CLAUDE.md:ro")
else
    echo "note: ${HOST_CLAUDE_MD} not found, skipping" >&2
fi
if [[ -d "$HOST_MEMORY_DIR" ]]; then
    EXTRA_MOUNTS+=(-v "${HOST_MEMORY_DIR}:/home/claude/.claude/projects/-workspace/memory")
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
