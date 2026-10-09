# syntax=docker/dockerfile:1
FROM eclipse-temurin:26-jdk-noble

ARG MVND_VERSION=1.0.6
ARG JJ_VERSION=0.45.1
ARG GIT_VERSION=2.56.1
ARG RUST_VERSION=1.99.0
ARG BUN_VERSION=1.4.2
ARG PNPM_VERSION=12.8.1
ARG CLAUDE_VERSION=2.1.332
ARG CODEX_VERSION=0.160.0
ARG OPENCODE_VERSION=1.18.34
ARG PLAYWRIGHT_VERSION=1.63.0
ARG PLAYWRIGHT_MCP_VERSION=0.0.83

# The container starts as root for the privileged setup (overlay mount, volume
# chowns) and on Linux drops to the host UID before exec'ing the user command —
# Linux bind mounts pass UIDs through literally, so root-in-container writes
# would otherwise land as root on the host. macOS/OrbStack stays root for the
# whole session because virtiofs is root-squashed (host user appears as uid=0)
# and lowerdir-uid-preserving overlay copy-up would leave an overlay upperdir
# unwritable for any non-root user. See CLAUDE.md for the full story.
# Either way $HOME stays /root and that's where everything lives — claude
# config, the Maven cache mount, the project bind-mount.

# Keep mvnd's daemon registry and logs separate from the Maven repository
# mounts; the state is container-local and does not need cache persistence.
ENV MVND_DAEMON_STORAGE=/root/.mvnd

# Maven Resolver's split local-repository layout routes remotely downloaded
# artifacts below remote-cache/ and `mvn install` output below local-installs/.
# At runtime maudebox bind-mounts the host's ~/.m2/repository RW only at
# remote-cache; local-installs stays in the ephemeral container layer. Put
# Resolver locks inside that shared bind so host and container Maven coordinate.
# MAVEN_OPTS covers conventional Maven and mvnw. The mvnd launcher copied below
# passes the same values as Maven user properties on every request, after
# project-level mvnd/JVM configuration has been loaded.
ENV MAVEN_OPTS="-Daether.enhancedLocalRepository.split=true -Daether.enhancedLocalRepository.remotePrefix=remote-cache -Daether.enhancedLocalRepository.localPrefix=local-installs -Daether.syncContext.named.basedir.locksDir=/root/.m2/repository/remote-cache/.locks"

COPY --chmod=0755 mvnd-wrapper /usr/local/bin/mvnd

# `less` parses $LESS in addition to argv, so this makes any `less` invocation
# (including pagers hard-coded as `less -FX` in the user's mounted jj/git
# config) pass ANSI colors through instead of rendering them as literal
# `ESC[…m` text.
ENV LESS=-R

# Advertise 24-bit color support so tools that gate truecolor output on
# $COLORTERM (jj's diff renderer, bat, delta, etc.) emit full RGB escapes.
ENV COLORTERM=truecolor

# Claude Code's native binary lives in /usr/local/bin (already in PATH), but
# it also checks that ~/.local/bin is on PATH and warns if not — that's where
# its launcher symlink lives by convention. Put it on PATH to silence the
# warning; the symlink itself is created in the Claude Code install step.
ENV PATH=/root/.local/bin:$PATH

# …which also means the updater-owned launcher shadows the pinned binary. The
# native installer stamps `installMethod=native` +
# `autoUpdatesProtectedForNative=true` into ~/.claude/state.json, and that pair
# makes Claude Code ignore `autoUpdates: false` — only DISABLE_AUTOUPDATER /
# DISABLE_UPDATES in the environment actually stop it. Left on, a background
# update stages a ~290 MB binary into the ephemeral container layer and
# re-points ~/.local/bin/claude at it, un-pinning $CLAUDE_VERSION and breaking
# the command outright if the staged file is incomplete. Same intent as the
# `check_for_update_on_startup = false` the wrapper writes for Codex.
ENV DISABLE_AUTOUPDATER=1

# Claude Code refuses --dangerously-skip-permissions when running as root
# unless IS_SANDBOX=1 signals the environment is already sandboxed. The
# container *is* the sandbox here (see the "Container runs as root" notes),
# so set it unconditionally.
ENV IS_SANDBOX=1

# Codex keeps all of its per-user state — auth.json, config.toml, sessions,
# and the SQLite state DB — under $CODEX_HOME (default ~/.codex). maudebox
# mounts a maudebox-state subpath there, so point CODEX_HOME at it explicitly.
# Codex hard-errors if CODEX_HOME is set to a path that doesn't exist, so the
# dir is created at build time too (covers a bare `docker run` with no volume).
ENV CODEX_HOME=/root/.codex

# opencode downloads and swaps in a new build on startup unless told not to.
# Same failure mode as Claude Code's updater: it would un-pin $OPENCODE_VERSION,
# and since the binary lives in root-owned /usr/local/bin while the session runs
# as the host UID after the Linux privilege drop, the replacement fails partway
# instead of cleanly. The config-file equivalent (`autoupdate: false`) is only
# honored at the global config path, so use the environment variable.
ENV OPENCODE_DISABLE_AUTOUPDATE=true

# maudebox names the terminal after the instance: the entrypoint emits OSC 2
# with $MAUDEBOX_INSTANCE, prompt.sh re-asserts it at every prompt, and the
# wrapper renames the tmux window host-side. opencode is the only bundled agent
# that fights this — it emits OSC 0 with the constant "OpenCode" (Claude Code
# and Codex emit no title escape at all), and under iTerm2's tmux control mode
# the emulator parses the pane stream directly, so that constant becomes the tab
# name. It identifies neither the project nor the session, so it is pure loss.
ENV OPENCODE_DISABLE_TERMINAL_TITLE=1

# Host gitconfig is bind-mounted read-only by the maudebox wrapper, so the user's identity
# and aliases work inside the container. But the host's commit.gpgsign=true
# (with 1Password's macOS-only ssh-sign program) would auto-fail every commit.
# These GIT_CONFIG_* env vars override the mounted config at runtime; the
# user can still bypass with `git -c commit.gpgsign=true commit ...` if they
# wire up agent forwarding themselves.
ENV GIT_CONFIG_COUNT=2 \
    GIT_CONFIG_KEY_0=commit.gpgsign  GIT_CONFIG_VALUE_0=false \
    GIT_CONFIG_KEY_1=tag.gpgSign     GIT_CONFIG_VALUE_1=false

# ── system packages ──────────────────────────────────────────────────────────
# gh ships from GitHub's own apt repo (cli.github.com/packages) which has
# both amd64 and arm64 debs, so no `uname -m` branching is needed. The repo
# is set up before the second apt-get update so gh installs in the same
# transaction as the base packages. git comes from the git-core PPA, since
# noble's own package is 2.43; the key is fetched by fingerprint and checked
# against it before being trusted, and the version is pinned via GIT_VERSION.
RUN apt-get update && apt-get install -y --no-install-recommends \
        curl \
        ca-certificates \
        gnupg \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod a+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && GIT_PPA_KEY=F911AB184317630C59970973E363C90F8F1B6217 \
    && curl -fsSL "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x${GIT_PPA_KEY}" \
        | gpg --dearmor -o /usr/share/keyrings/git-core-ppa.gpg \
    && gpg --show-keys --with-colons /usr/share/keyrings/git-core-ppa.gpg | grep -q "^fpr:::::::::${GIT_PPA_KEY}:" \
    && echo "deb [signed-by=/usr/share/keyrings/git-core-ppa.gpg] https://ppa.launchpadcontent.net/git-core/ppa/ubuntu noble main" \
        > /etc/apt/sources.list.d/git-core-ppa.list \
    && apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        fuse3 \
        gh \
        git=1:${GIT_VERSION}-* \
        jq \
        less \
        linux-tools-generic \
        ncurses-term \
        openssh-client \
        python-is-python3 \
        python3 \
        python3-dev \
        python3-pip \
        python3-venv \
        ripgrep \
        rsync \
        sudo \
        tzdata \
        unzip \
        util-linux \
        vim \
    && rm -rf /var/lib/apt/lists/*

# Ubuntu's /usr/bin/perf is a wrapper that dispatches to
# /usr/lib/linux-tools/$(uname -r)/perf based on the *running* kernel. Inside a
# container uname -r reports the host kernel, which won't match the version the
# noble package shipped, so the wrapper bails with "perf not found for kernel".
# Symlink straight to the bundled binary to bypass the dispatch — perf is
# forward/backward compatible enough for the common cases (cycles, instructions,
# userspace stacks). The host wrapper adds CAP_PERFMON to the container, which
# also makes Docker's capability-aware seccomp profile admit perf_event_open(2).
# The Linux entrypoint drops capabilities with the host UID, so profiling beyond
# the host's perf_event_paranoid level still needs `sudo perf …`.
RUN ln -sf "$(ls -d /usr/lib/linux-tools/*/perf | head -1)" /usr/local/bin/perf

# fuse3 supplies the setuid `fusermount3` helper every libfuse client (sshfs,
# rclone, gocryptfs, …) shells out to; the client itself is left to
# `sudo apt-get install …` inside the container. Mounting still needs the
# wrapper's `--fuse` (which exposes /dev/fuse and adds SYS_ADMIN) — without it
# fusermount3 gets EPERM from mount(2). `user_allow_other` lets a FUSE mount
# made by the dropped-privilege user carry `allow_other`, so root (and thus
# `sudo`) can see through it; the package ships the option commented out.
RUN sed -i 's/^#\s*user_allow_other/user_allow_other/' /etc/fuse.conf \
 && grep -q '^user_allow_other' /etc/fuse.conf || echo user_allow_other >> /etc/fuse.conf

# On Linux the entrypoint drops to a "host" user at HOST_UID before exec'ing
# the user command, so privileged work (apt-get, mounts, etc.) needs sudo.
# Grant passwordless sudo to that fixed username; the rule is inert on
# macOS/OrbStack where the session stays root.
RUN echo 'host ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/host \
 && chmod 0440 /etc/sudoers.d/host

# Claude Code reads /etc/claude-code/managed-mcp.json as enterprise-managed
# MCP scope. The maudebox wrapper materializes this file from the user's
# config.toml [mcp.NAME] tables and bind-mounts it at the path below; pre-
# creating the parent dir lets the mount target's parent always exist even
# when no MCP servers are configured (the wrapper just skips the mount).
RUN mkdir -p /etc/claude-code

# Codex reads /etc/codex/config.toml as its lowest-precedence "system" config
# layer. The maudebox wrapper materializes it from the user's config.toml
# [mcp.NAME] tables (translated to Codex's [mcp_servers.NAME] shape) plus a
# sandbox default, and bind-mounts it there; the user's own ~/.codex/config.toml
# still overrides it. Pre-create /etc/codex so the mount target's parent exists,
# and /root/.codex so $CODEX_HOME resolves even without the state-volume mount.
RUN mkdir -p /etc/codex /root/.codex

# opencode reads /etc/opencode/opencode.json as its "managed" config layer. The
# maudebox wrapper materializes it from the user's config.toml [mcp.NAME] tables
# (translated to opencode's own MCP dialect) and bind-mounts it there. Unlike
# Codex's system layer this is the *highest*-precedence layer, matching how
# Claude Code treats /etc/claude-code/managed-mcp.json — so it carries MCP
# servers only, and nothing a user would reasonably want to override per project.
RUN mkdir -p /etc/opencode

# ── mvnd ──────────────────────────────────────────────────────────────────────
# Detect host arch so the image builds on both amd64 and arm64
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  MVND_ARCH="linux-amd64"  ;; \
        aarch64) MVND_ARCH="linux-aarch64" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    curl -fsSL \
        "https://downloads.apache.org/maven/mvnd/${MVND_VERSION}/maven-mvnd-${MVND_VERSION}-${MVND_ARCH}.zip" \
        -o /tmp/mvnd.zip \
    && curl -fsSL \
        "https://downloads.apache.org/maven/mvnd/${MVND_VERSION}/maven-mvnd-${MVND_VERSION}-${MVND_ARCH}.zip.sha512" \
        -o /tmp/mvnd.zip.sha512 \
    && (cd /tmp && awk '{print $1 "  mvnd.zip"}' mvnd.zip.sha512 | sha512sum -c -) \
    && unzip /tmp/mvnd.zip -d /opt \
    && mv "/opt/maven-mvnd-${MVND_VERSION}-${MVND_ARCH}" /opt/mvnd \
    && rm /tmp/mvnd.zip /tmp/mvnd.zip.sha512 \
    && ln -s /usr/local/bin/mvnd /usr/local/bin/mvn

# ── Claude Code (native binary, no Node.js required) ─────────────────────────
# The installer drops a launcher symlink in ~/.local/bin/claude pointing into
# ~/.local/share/claude/versions/<ver>. We resolve the symlink and move the
# real binary to /usr/local/bin so it lives outside any volume mount path,
# then re-point the launcher symlink at it: the native binary records its
# installMethod and warns at runtime if ~/.local/bin/claude is missing.
RUN curl --proto '=https' --tlsv1.2 -fsSL https://claude.ai/install.sh -o /tmp/install-claude.sh \
 && bash /tmp/install-claude.sh "$CLAUDE_VERSION" \
 && rm /tmp/install-claude.sh \
 && CLAUDE_LINK="$(ls "$HOME/.local/bin/claude" "$HOME/.claude/bin/claude" 2>/dev/null | head -1)" \
 && CLAUDE_BIN="$(readlink -f "$CLAUDE_LINK")" \
 && mv "$CLAUDE_BIN" /usr/local/bin/claude \
 && chmod a+rx /usr/local/bin/claude \
 && rm -rf "$HOME/.local/share/claude" "$HOME/.claude" \
 && ln -sf /usr/local/bin/claude "$HOME/.local/bin/claude"

# ── Codex (installer-managed "standalone" layout) ────────────────────────────
# `codex remote-control start` — the daemon that lets the ChatGPT app (and a
# local `codex --remote` TUI) drive a session — refuses to run against a plain
# binary. It requires the standalone install the official installer lays down at
# $CODEX_HOME/packages/standalone/current/codex, because it starts (and updates)
# the app-server from that fixed path. Reproduce that layout from the release
# "package" bundle, which also carries the vendored bwrap and rg codex expects
# (so the daemon's sandbox helper is present without an apt install).
#
# Stage it under /opt, outside the maudebox-state volume: $CODEX_HOME is a volume
# subpath that starts empty at runtime, so a build-time install there would be
# shadowed by the mount. The entrypoint symlinks the volume-backed
# $CODEX_HOME/packages/standalone/current at this /opt release on first launch —
# a symlink, not a ~336 MB copy into the volume. The interactive `codex` on PATH
# is the same standalone binary; `current` is version-agnostic so an image
# rebuild with a new CODEX_VERSION is picked up without touching the volume.
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  CODEX_TARGET="x86_64-unknown-linux-musl"  ;; \
        aarch64) CODEX_TARGET="aarch64-unknown-linux-musl" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    REL="/opt/codex/packages/standalone/releases/${CODEX_VERSION}-${CODEX_TARGET}"; \
    mkdir -p "$REL"; \
    curl -fsSL \
        "https://github.com/openai/codex/releases/download/rust-v${CODEX_VERSION}/codex-package-${CODEX_TARGET}.tar.gz" \
        -o /tmp/codex-package.tar.gz \
    && tar -xzf /tmp/codex-package.tar.gz -C "$REL" \
    && rm /tmp/codex-package.tar.gz \
    && ln -sf bin/codex "$REL/codex" \
    && ln -sf "releases/${CODEX_VERSION}-${CODEX_TARGET}" /opt/codex/packages/standalone/current \
    && chmod -R a+rX /opt/codex \
    && ln -sf /opt/codex/packages/standalone/current/codex /usr/local/bin/codex

# ── opencode ─────────────────────────────────────────────────────────────────
# A single ~180 MB bun-compiled binary in a per-arch tarball, so it drops
# straight into /usr/local/bin — no installer-managed layout to reproduce (see
# the Codex step above for the contrast). Verified against the release asset's
# recorded digest, same as jj and pnpm.
#
# Two variants exist per Linux arch beyond the musl/glibc split: the x64
# "baseline" build targets CPUs without AVX2. We take the non-baseline build
# deliberately — it is faster and every machine this image is built for has
# AVX2. A pre-Haswell host would need `-baseline` here instead (the symptom is
# SIGILL on the first `opencode` invocation, not a graceful error).
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  OC_ARCH="x64"   ;; \
        aarch64) OC_ARCH="arm64" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    curl -fsSL \
        "https://github.com/anomalyco/opencode/releases/download/v${OPENCODE_VERSION}/opencode-linux-${OC_ARCH}.tar.gz" \
        -o /tmp/opencode.tar.gz \
    && EXPECTED="$(curl -fsSL "https://api.github.com/repos/anomalyco/opencode/releases/tags/v${OPENCODE_VERSION}" \
        | jq -r --arg name "opencode-linux-${OC_ARCH}.tar.gz" '.assets[] | select(.name == $name) | .digest | sub("^sha256:"; "")')" \
    && test -n "$EXPECTED" && test "$EXPECTED" != null \
    && echo "$EXPECTED  /tmp/opencode.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/opencode.tar.gz -C /usr/local/bin opencode \
    && chmod a+rx /usr/local/bin/opencode \
    && rm /tmp/opencode.tar.gz

# ── jujutsu ───────────────────────────────────────────────────────────────────
# Use musl binaries: statically linked, no libc version dependency
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  JJ_ARCH="x86_64-unknown-linux-musl"  ;; \
        aarch64) JJ_ARCH="aarch64-unknown-linux-musl"  ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    curl -fsSL \
        "https://github.com/jj-vcs/jj/releases/download/v${JJ_VERSION}/jj-v${JJ_VERSION}-${JJ_ARCH}.tar.gz" \
        -o /tmp/jj.tar.gz \
    && EXPECTED="$(curl -fsSL "https://api.github.com/repos/jj-vcs/jj/releases/tags/v${JJ_VERSION}" \
        | jq -r --arg name "jj-v${JJ_VERSION}-${JJ_ARCH}.tar.gz" '.assets[] | select(.name == $name) | .digest | sub("^sha256:"; "")')" \
    && test -n "$EXPECTED" && test "$EXPECTED" != null \
    && echo "$EXPECTED  /tmp/jj.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/jj.tar.gz -C /usr/local/bin ./jj \
    && chmod +x /usr/local/bin/jj \
    && rm /tmp/jj.tar.gz

# ── rust ─────────────────────────────────────────────────────────────────────
# Install via rustup into /usr/local so the toolchain lives outside any volume
# mount — an opt-in `~/.cargo` overlay would otherwise hide the binaries.
# CARGO_HOME and RUSTUP_HOME are set permanently (matches the official
# rust:slim image); a+w on both lets the Linux dropped-privilege user populate
# the registry cache and run `cargo install` without sudo. The rustup-init
# binary is the smallest bootstrap surface — fetch the pinned version, run
# once with a fixed default toolchain, then drop it.
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo
ENV PATH=/usr/local/cargo/bin:$PATH

RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  RUST_ARCH="x86_64-unknown-linux-gnu"  ;; \
        aarch64) RUST_ARCH="aarch64-unknown-linux-gnu" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    RUSTUP_VERSION="1.29.1"; \
    curl --proto '=https' --tlsv1.2 -fsSL \
        "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${RUST_ARCH}/rustup-init" \
        -o /tmp/rustup-init \
    && curl --proto '=https' --tlsv1.2 -fsSL \
        "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${RUST_ARCH}/rustup-init.sha256" \
        -o /tmp/rustup-init.sha256 \
    && (cd /tmp && awk '{print $1 "  rustup-init"}' rustup-init.sha256 | sha256sum -c -) \
    && chmod +x /tmp/rustup-init \
    && /tmp/rustup-init -y \
        --no-modify-path \
        --profile minimal \
        --default-toolchain "${RUST_VERSION}" \
        --default-host "${RUST_ARCH}" \
    && rm /tmp/rustup-init /tmp/rustup-init.sha256 \
    && chmod -R a+w "$RUSTUP_HOME" "$CARGO_HOME"

# ── bun ──────────────────────────────────────────────────────────────────────
# Single statically-linked binary inside a zip; arch-suffixed asset names
# follow the same `uname -m` mapping as mvnd/jj. The glibc build matches the
# noble base; bun also ships a `-musl` variant we deliberately don't use.
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  BUN_ARCH="x64"     ;; \
        aarch64) BUN_ARCH="aarch64" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    curl -fsSL \
        "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-${BUN_ARCH}.zip" \
        -o /tmp/bun.zip \
    && curl -fsSL \
        "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/SHASUMS256.txt" \
        -o /tmp/bun-shasums.txt \
    && (cd /tmp && grep "  bun-linux-${BUN_ARCH}.zip$" bun-shasums.txt | awk '{print $1 "  bun.zip"}' | sha256sum -c -) \
    && unzip -j /tmp/bun.zip "bun-linux-${BUN_ARCH}/bun" -d /usr/local/bin \
    && chmod +x /usr/local/bin/bun \
    && rm /tmp/bun.zip /tmp/bun-shasums.txt

# ── pnpm ─────────────────────────────────────────────────────────────────────
# pnpm 11 ships a small native launcher plus a `dist/` tree of JS the launcher
# exec's into — they must stay co-located, so we extract the whole tarball to
# /opt/pnpm and symlink the launcher onto PATH (same shape as mvnd).
RUN set -eux; \
    ARCH="$(uname -m)"; \
    case "$ARCH" in \
        x86_64)  PNPM_ARCH="x64"   ;; \
        aarch64) PNPM_ARCH="arm64" ;; \
        *)       echo "Unsupported arch: $ARCH" && exit 1 ;; \
    esac; \
    mkdir -p /opt/pnpm \
    && curl -fsSL \
        "https://github.com/pnpm/pnpm/releases/download/v${PNPM_VERSION}/pnpm-linux-${PNPM_ARCH}.tar.gz" \
        -o /tmp/pnpm.tar.gz \
    && EXPECTED="$(curl -fsSL "https://api.github.com/repos/pnpm/pnpm/releases/tags/v${PNPM_VERSION}" \
        | jq -r --arg name "pnpm-linux-${PNPM_ARCH}.tar.gz" '.assets[] | select(.name == $name) | .digest | sub("^sha256:"; "")')" \
    && test -n "$EXPECTED" && test "$EXPECTED" != null \
    && echo "$EXPECTED  /tmp/pnpm.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/pnpm.tar.gz -C /opt/pnpm \
    && rm /tmp/pnpm.tar.gz \
    && ln -s /opt/pnpm/pnpm /usr/local/bin/pnpm

# Make `bun install -g …` and `pnpm install -g …` discoverable without further
# setup. bun's global-install dir defaults to ~/.bun/bin; pnpm requires
# PNPM_HOME to be set and on PATH or it prints "Run `pnpm setup`…" and globals
# land in a dir the shell can't find. Both dirs also make convenient overlay
# targets — add `~/.bun:~/.bun:overlay` or
# `~/.local/share/pnpm:~/.local/share/pnpm:overlay` to your config to give
# each worktree its own writable cache layered over a shared host warm-start.
# Pin bun's install root so it doesn't depend on $HOME being set (a Docker
# build can run with HOME unset, and bun then aborts with "No global directory
# found"). /root/.bun is the same dir bun's default ($HOME/.bun) resolves to at
# runtime, so build and runtime agree.
ENV BUN_INSTALL=/root/.bun
ENV PNPM_HOME=/root/.local/share/pnpm
ENV PATH=/root/.bun/bin:/opt/bun/bin:/root/.local/share/pnpm:$PATH

# ── Playwright (browser automation + MCP for Claude) ──────────────────────────
# No Node.js lives in this image, so Playwright runs under bun. `bun install -g`
# fetches the `playwright` CLI and the `@playwright/mcp` server but only links
# their package `cli.js` into <root>/bin via a `#!/usr/bin/env node` shebang
# symlink — which can't run here. So we replace those two bin entries with
# wrappers that `exec bun <cli.js>`; bun ignores the shebang and executes the JS
# directly. We resolve each symlink to its real cli.js and `rm` the symlink
# *before* writing the wrapper — writing through the still-present symlink would
# clobber cli.js itself (the wrapper would then point at its own text). The
# server's bin is `playwright-mcp` — point an `[mcp.playwright]` table at it in
# your config.toml to let Claude Code drive a browser.
#
# This install root is /opt/bun, NOT the runtime BUN_INSTALL (/root/.bun), and
# the distinction is load-bearing: the Linux entrypoint chowns the whole /root
# tree to the host UID on every launch, so a couple-thousand-file Playwright
# install under /root/.bun would be re-chowned on each fresh container — a
# visible pre-prompt pause. Keeping it under /opt (world-readable/executable via
# `chmod -R a+rX`, like the Rust toolchain under /usr/local and the browsers
# under /ms-playwright) sits it outside that sweep. /root/.bun stays empty at
# build time for the user's own runtime `bun install -g`. Both bin dirs are on
# PATH, with /root/.bun/bin first so user globals win.
#
# Browsers install into a system path (PLAYWRIGHT_BROWSERS_PATH) rather than the
# per-user default under ~/.cache, so they sit outside any volume or overlay and
# every worktree shares the installed Chromium revisions instead of re-downloading
# per container. The CLI and MCP can depend on different Playwright versions, so
# install Chromium through each package's own CLI; matching revisions are reused.
# `--with-deps` apt-installs Chromium's shared libraries (we're still
# root at build time). Only Chromium is bundled; run `playwright install firefox
# webkit` by hand if you need the others. Chromium ships native amd64 and arm64
# builds, so no `uname -m` branching is needed — Playwright fetches the build
# matching the host arch.
ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright
RUN set -eux; \
    export BUN_INSTALL=/opt/bun; \
    bun install -g \
        "playwright@${PLAYWRIGHT_VERSION}" \
        "@playwright/mcp@${PLAYWRIGHT_MCP_VERSION}"; \
    for name in playwright playwright-mcp; do \
        cli="$(readlink -f "$BUN_INSTALL/bin/$name")"; \
        rm "$BUN_INSTALL/bin/$name"; \
        printf '#!/bin/sh\nexec bun %s "$@"\n' "$cli" > "$BUN_INSTALL/bin/$name"; \
        chmod +x "$BUN_INSTALL/bin/$name"; \
    done; \
    chmod -R a+rX "$BUN_INSTALL"; \
    playwright install --with-deps chromium; \
    mcp_playwright_cli="$(bun -e 'const path = require("node:path"); console.log(path.join(path.dirname(require.resolve("playwright/package.json", { paths: [process.argv[1]] })), "cli.js"));' \
        "$BUN_INSTALL/install/global/node_modules/@playwright/mcp")"; \
    bun "$mcp_playwright_cli" install --with-deps chromium; \
    chmod -R a+rX "$PLAYWRIGHT_BROWSERS_PATH"; \
    rm -rf /var/lib/apt/lists/*

# Overlay mount points (e.g. /maudebox/overlay-N/{lower,upper}) are created
# at runtime by Docker when the wrapper passes -v for them, so no build-time
# mkdir is needed. The merged overlayfs target is whatever path the user
# picks in the mount spec; the entrypoint creates it on demand. The project
# itself is bind-mounted by the maudebox wrapper at its *host* path (so
# jj/git worktree metadata resolves), and the entrypoint adds a
# /root/<basename> symlink pointing at it.

# ── shell init: prompt + user aliases ────────────────────────────────────────
# /etc/bash.bashrc is sourced first by interactive non-login shells; /root/.bashrc
# from the noble base then sets its own PS1, which would override ours. Source
# our scripts from both — /root/.bashrc runs last and wins.
#
# aliases.sh consumes the MAUDEBOX_ALIASES env var the wrapper builds from
# the user's ~/.maudebox `[aliases]` table, installing each entry as a bash
# alias.
COPY --chmod=0644 prompt.sh  /etc/profile.d/dev-prompt.sh
COPY --chmod=0644 aliases.sh /etc/profile.d/maudebox-aliases.sh
RUN { echo '. /etc/profile.d/dev-prompt.sh';        echo '. /etc/profile.d/maudebox-aliases.sh'; } >> /etc/bash.bashrc \
 && { echo '. /etc/profile.d/dev-prompt.sh';        echo '. /etc/profile.d/maudebox-aliases.sh'; } >> /root/.bashrc

# ── in-container helper for `maudebox keep` ───────────────────────────────────
# Lets the user preserve an ephemeral workspace from inside the container by
# touching a flag file in the per-instance state dir bind-mounted by the host
# wrapper. Inert outside ephemeral runs (the dir isn't mounted).
COPY --chmod=0755 maudebox-keep /usr/local/bin/maudebox-keep

# ── entrypoint ────────────────────────────────────────────────────────────────
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

WORKDIR /root

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["bash"]
