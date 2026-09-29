# Sandboxed Claude Code container.
# Runs claude as a non-root user with only the project dir mounted in —
# no host dotfiles, SSH keys, AWS creds, or other secrets are visible.

FROM node:20-trixie-slim

# Minimal toolset: git for repo ops, ripgrep for fast search (Claude Code
# shells out to it), ca-certificates for TLS to the Anthropic API.
# jq for JSON wrangling, python3 + venv for scripting (no bare pip on Debian —
# use a venv), build-essential so npm can compile native addons.
# openssh-client for git-over-SSH remotes, unzip/zip for archives, vim as an
# in-container editor. gh (GitHub CLI) is installed separately below since it
# isn't in the Debian repos.
RUN apt-get update && apt-get install -y --no-install-recommends \
        git \
        ripgrep \
        ca-certificates \
        curl \
        less \
        procps \
        jq \
        python3 \
        python3-venv \
        build-essential \
        openssh-client \
        unzip \
        zip \
        vim \
    && rm -rf /var/lib/apt/lists/*

# GitHub CLI isn't packaged in Debian — pull it from GitHub's own apt repo.
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g @anthropic-ai/claude-code

# Non-root user, uid/gid overridable at build time so files written into
# the bind-mounted project dir come out owned by you, not root.
# The base image already ships a "node" user/group at 1000:1000, so reuse
# it when it matches (the common case) and only create a fresh one otherwise.
ARG USER_UID=1000
ARG USER_GID=1000
RUN if getent group ${USER_GID} >/dev/null; then \
        EXISTING_GROUP=$(getent group ${USER_GID} | cut -d: -f1); \
    else \
        groupadd -g ${USER_GID} claude; \
        EXISTING_GROUP=claude; \
    fi \
    && if getent passwd ${USER_UID} >/dev/null; then \
        usermod -l claude -d /home/claude -m -g ${EXISTING_GROUP} $(getent passwd ${USER_UID} | cut -d: -f1); \
    else \
        useradd -m -u ${USER_UID} -g ${EXISTING_GROUP} -s /bin/bash claude; \
    fi

# Pre-create the dir the claude-sandbox-state volume mounts over, owned by
# the right user — otherwise Docker creates it as root on first run and the
# CLI can never persist the login session (looks like "login successful"
# followed by an immediate "not logged in" loop).
RUN mkdir -p /home/claude/.claude && chown ${USER_UID}:${USER_GID} /home/claude/.claude

USER claude
WORKDIR /workspace

# Global npm dir (/usr/local) is root-owned, so the CLI's self-updater
# can't write to it as the "claude" user. Rebuild the image to bump the
# version instead (`npm install -g @anthropic-ai/claude-code` above) —
# disable the in-container auto-update attempt so it doesn't nag/fail.
ENV DISABLE_AUTOUPDATER=1

# Keep ALL of Claude Code's state under the volume-backed dir. By default the
# OAuth token lands in .claude/.credentials.json (on the volume) but the
# account link + onboarding flag live in ~/.claude.json (in $HOME, above the
# mount) — so with --rm the container looks logged-out every run despite a
# valid cached token. Pointing CLAUDE_CONFIG_DIR into the persisted .claude
# dir keeps token and account state together, so /login survives across runs.
ENV CLAUDE_CONFIG_DIR=/home/claude/.claude

ENTRYPOINT ["claude"]
