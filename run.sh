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
#   - Three things ARE brought in, deliberately: your global CLAUDE.md and
#     screenshots (read-only), and your memory/ notes (writable, so memories
#     saved in the sandbox persist on the host). Everything else in ~/.claude
#     (auth tokens, MCP server configs with API keys, hooks) stays out.
#   - One credential is passed in if present: a GitHub token from
#     ~/.config/claude-sandbox/github-token, for HTTPS git and gh. SSH keys
#     and the SSH agent stay on the host.
#
#   - Nix packages persist in a named Docker volume, claude-sandbox-nix. The
#     host's own /nix is never mounted.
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

# Extras: global CLAUDE.md and screenshots (read-only), and this host's memory
# notes (writable). The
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

# Optional GitHub access over HTTPS, using a fine-grained token kept in its own
# file. SSH-style GitHub remotes are rewritten to HTTPS via environment config,
# inside the container only, so the repo's own .git/config is left alone.
# Claude can read this token, so keep it read-only and limited to a few repos.
GITHUB_TOKEN_FILE="${HOME}/.config/claude-sandbox/github-token"
GIT_ARGS=()
if [[ -r "$GITHUB_TOKEN_FILE" ]]; then
    GH_TOKEN="$(<"$GITHUB_TOKEN_FILE")"
    export GH_TOKEN
    GIT_ARGS+=(
        -e GH_TOKEN  # name only: keeps the value out of the process list
        -e GIT_CONFIG_COUNT=3
        -e "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
        -e "GIT_CONFIG_VALUE_0=!gh auth git-credential"
        -e "GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf"
        -e "GIT_CONFIG_VALUE_1=git@github.com:"
        -e "GIT_CONFIG_KEY_2=url.https://github.com/.insteadOf"
        -e "GIT_CONFIG_VALUE_2=ssh://git@github.com/"
    )
else
    echo "note: ${GITHUB_TOKEN_FILE} not found, no GitHub access in sandbox" >&2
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
    -v claude-sandbox-nix:/nix \
    "${EXTRA_MOUNTS[@]}" \
    "${GIT_ARGS[@]}" \
    "$IMAGE_NAME" "$@"
