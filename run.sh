#!/usr/bin/env bash
# Launch Claude Code in a sandboxed container.
#
# What's isolated:
#   - Only $PROJECT_DIR is mounted in, at /workspace. Your home directory,
#     ~/.ssh, ~/.aws, ~/.config, etc. are never visible to the container.
#   - Claude Code's own state (OAuth session, history) lives in a host
#     directory, ~/.claude-sandbox, separate from your host ~/.claude — so a
#     host login never leaks in, and container login never leaks out. It's a
#     plain host dir rather than a named Docker volume so it survives
#     `docker volume rm/prune` and can be backed up like any other file.
#     NOTE: this only fully persists because the Dockerfile sets
#     CLAUDE_CONFIG_DIR to the mounted .claude dir. Without it, the OAuth
#     token would persist but the account link + onboarding flag (normally
#     ~/.claude.json, which sits ABOVE this mount) would be lost each run,
#     forcing a re-login.
#   - Two things ARE brought in read-only, deliberately: your global
#     CLAUDE.md and your memory/ notes. Neither carries credentials —
#     everything else in ~/.claude (auth tokens, MCP server configs with
#     API keys, hooks) stays out.
#
# Auth: this uses your Claude subscription (Pro/Max), not an API key.
# First run, log in inside the container with `/login` (Claude Code will
# print a URL — open it in any browser, on any device, and paste back the
# code). Both the token and the account record are then cached in
# ~/.claude-sandbox (see CLAUDE_CONFIG_DIR note above), so you
# won't need to log in again on subsequent runs.
#
# Usage:
#   ./run.sh /path/to/project

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_NAME="claude-sandbox"

# Opt-in cache-busting rebuild. Normally the build reuses Docker's layer cache,
# so launches are near-instant — but that also means the cached `npm install`
# layer keeps serving whatever Claude version was first baked in. Pass
# --rebuild to force a clean build (docker build --no-cache), which re-fetches
# the latest @anthropic-ai/claude-code. Slower, since it also re-runs the apt
# layers, so use it only when you actually want to upgrade.
BUILD_FLAGS=()
REMAINING=()
for arg in "$@"; do
    case "$arg" in
        --rebuild) BUILD_FLAGS+=(--no-cache) ;;
        *)         REMAINING+=("$arg") ;;
    esac
done
set -- ${REMAINING[@]+"${REMAINING[@]}"}

PROJECT_DIR="${1:-$(pwd)}"
if [[ ! -d "$PROJECT_DIR" ]]; then
    echo "error: project dir not found: $PROJECT_DIR" >&2
    exit 1
fi
PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
shift || true

# No user-remapping build args: the image bakes a generic "claude" user and the
# effective UID/GID is chosen at runtime via --user below. So the image is
# host-agnostic and the build never branches on your uid/gid.
docker build ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} \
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

# Persisted Claude state (login, history, transcripts). Pre-create it — and the
# parents of the nested memory mount — as you, before docker run. Otherwise
# Docker creates any missing mount-point dirs as root, and Claude (running as
# your UID) gets EACCES writing session transcripts next to memory/.
STATE_DIR="${HOME}/.claude-sandbox"
mkdir -p "${STATE_DIR}/projects/-workspace/memory"
touch "${STATE_DIR}/CLAUDE.md"

# Run as your host UID with group 0 (root group). The UID makes files written
# into the /workspace bind mount come out owned by you; group 0 is what the home
# + state dirs are group-writable for (see Dockerfile), so the persisted login
# and config stay writable no matter which UID this is.
docker run --rm -it \
    --name "claude-sandbox-$$" \
    --user "$(id -u):0" \
    --network bridge \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --pids-limit 512 \
    -v "${PROJECT_DIR}:/workspace" \
    -v "${STATE_DIR}:/home/claude/.claude" \
    "${EXTRA_MOUNTS[@]}" \
    "$IMAGE_NAME" "$@"
