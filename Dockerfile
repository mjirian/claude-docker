# Sandboxed Claude Code container.
# Runs claude as a non-root user with only the project dir mounted in —
# no host dotfiles, SSH keys, AWS creds, or other secrets are visible.

# Claude Code requires Node >=22 (as of claude-code 2.1.x). node:20 silently
# caps you to older releases — keep this at 22+ or `npm install -g
# @anthropic-ai/claude-code` can never fetch the newest version.
FROM node:22-trixie-slim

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

# Non-root user. The base node:20 image ships a "node" user/group at 1000:1000;
# rename it to "claude" and give it /home/claude. The container's *effective*
# UID/GID is chosen at runtime by run.sh via `docker run --user`, so there is
# no host-specific build-time juggling anymore (that logic used to live here and
# was brittle — it branched on build args and failed on UID/GID edge cases).
#
# To let an arbitrary runtime UID still write its home + persisted state, the
# home tree is owned by group 0 and made group-writable; run.sh runs the
# container as `--user <uid>:0`. For the common 1000:1000 host this is a no-op
# match anyway.
RUN usermod -l claude -d /home/claude -m node \
    && groupmod -n claude node \
    && mkdir -p /home/claude/.claude \
    && chown -R 1000:0 /home/claude \
    && chmod -R g+rwX /home/claude

# Unknown runtime UIDs have no passwd entry, so $HOME would default to "/".
# Pin it to the writable home so the CLI's state (and CLAUDE_CONFIG_DIR below)
# resolves correctly regardless of which --user run.sh picks.
ENV HOME=/home/claude

# Nix, for projects with a flake.nix. Single-user install, so no daemon is
# needed; that requires /nix to be owned by the installing user. run.sh mounts
# a named volume over /nix, which Docker fills from this image on first use.
RUN install -d -o 1000 -g 0 /nix \
    && install -d /etc/nix \
    && echo "experimental-features = nix-command flakes" > /etc/nix/nix.conf

USER claude
RUN curl -fsSL https://nixos.org/nix/install | sh -s -- --no-daemon --no-channel-add \
    && /home/claude/.nix-profile/bin/nix --version
ENV PATH=/home/claude/.nix-profile/bin:$PATH

WORKDIR /workspace

# Global npm dir (/usr/local) is root-owned, so the CLI's self-updater
# can't write to it as the "claude" user. Rebuild the image to bump the
# version instead (`npm install -g @anthropic-ai/claude-code` above) —
# disable the in-container auto-update attempt so it doesn't nag/fail.
ENV DISABLE_AUTOUPDATER=1

# Keep ALL of Claude Code's state under the mounted ~/.claude dir (backed by
# ~/.claude-sandbox on the host, see run.sh). By default the
# OAuth token lands in .claude/.credentials.json (on the mount) but the
# account link + onboarding flag live in ~/.claude.json (in $HOME, above the
# mount) — so with --rm the container looks logged-out every run despite a
# valid cached token. Pointing CLAUDE_CONFIG_DIR into the persisted .claude
# dir keeps token and account state together, so /login survives across runs.
ENV CLAUDE_CONFIG_DIR=/home/claude/.claude

ENTRYPOINT ["claude"]
