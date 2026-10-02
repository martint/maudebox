#!/bin/bash
# entrypoint.sh – optionally mounts a per-worktree overlayfs at a user-chosen
# path, sets up the persistent Claude state symlink, then exec's the user
# command. Runs as root for the parts that need it (overlay mount,
# /etc/passwd rewrite, chowns); on Linux drops to the host UID/GID before
# exec so writes to bind-mounted host paths don't end up root-owned on the
# host.
#
# Requires:
#   --cap-add SYS_ADMIN  (or --privileged)
#   --mount type=volume,src=maudebox-state,dst=/root/.claude,volume-subpath=claude
#   --mount type=volume,src=maudebox-state,dst=/root/.codex,volume-subpath=codex
#   --mount type=volume,src=maudebox-state,dst=/root/.config/gh,volume-subpath=gh
#   --mount type=volume,src=maudebox-state,dst=/root/.ssh,volume-subpath=ssh
#       (all optional; together they persist Claude + Codex + gh login and SSH keys)
#   -v <project>:<project>          (bind-mount at the host path)
#   HOST_PROJECT_DIR=<project>      (env var; entrypoint adds a /root/<basename> symlink and cd's there)
#   HOST_UID, HOST_GID              (env vars; if set, drop privileges to those
#                                    before exec'ing the user command — Linux only)
#
# Optional (set together by the wrapper for each spec that uses overlay mode):
#   -v <host_path>:/maudebox/overlay-N/lower:ro
#   -v <per-worktree-volume>:/maudebox/overlay-N/upper
#   MAUDEBOX_OVERLAYS=<lower>:<upper>:<target>\n... (one triple per overlay)
#       The entrypoint loops over these and mounts each overlayfs. Without
#       this env var, no overlay setup happens at all.
#
#   --device /dev/fuse            (opt-in via the wrapper's `--fuse`; the
#                                  entrypoint only relaxes the node's mode so a
#                                  dropped-privilege client can open it)
#
set -euo pipefail

HOME_DIR="${HOME:-/root}"

# ── overlay setup (opt-in, multi) ─────────────────────────────────────────────
# The wrapper sets this up only for mount specs that requested `overlay` mode.
# MAUDEBOX_OVERLAYS holds one `lower:upper:target` triple per line. Without
# any overlays, /maudebox/overlay-* isn't even mounted and this block is a
# no-op.
if [ -n "${MAUDEBOX_OVERLAYS:-}" ]; then
    while IFS=':' read -r lower upper target; do
        [ -n "$lower" ] || continue
        if mountpoint -q "$target"; then
            echo "[entrypoint] $target already mounted, skipping"
            continue
        fi
        if [ ! -d "$lower" ] || [ -z "$(ls -A "$lower" 2>/dev/null)" ]; then
            echo "[entrypoint] $lower is empty/missing – skipping overlay -> $target"
            continue
        fi
        echo "[entrypoint] Setting up overlayfs: $lower -> $target"
        # upperdir and workdir must be on the same filesystem AND that fs must
        # not itself be overlayfs. The upper is a Docker named volume (host-fs
        # backed), so we put both subdirs inside it.
        mkdir -p "$target" "$upper/upper" "$upper/work"
        mount -t overlay overlay \
            -o "lowerdir=$lower,upperdir=$upper/upper,workdir=$upper/work" \
            "$target"
    done <<< "$MAUDEBOX_OVERLAYS"
fi

# ── Claude state symlink ──────────────────────────────────────────────────────
# Redirect ~/.claude.json (login token + project state) into the persistent
# ~/.claude volume so authentication survives container restarts.
CLAUDE_DIR="$HOME_DIR/.claude"
if [ -d "$CLAUDE_DIR" ]; then
    CLAUDE_SETTINGS="$CLAUDE_DIR/settings.json"
    HOST_CLAUDE_SETTINGS="$HOME_DIR/.maudebox-host-claude-settings.json"
    if [ ! -e "$CLAUDE_SETTINGS" ] && [ -f "$HOST_CLAUDE_SETTINGS" ]; then
        # Host settings are a bootstrap snapshot. Once copied, Claude owns the
        # namespace copy so `/model` and other preference changes persist
        # without writing back through the container boundary.
        (umask 077 && cp "$HOST_CLAUDE_SETTINGS" "$CLAUDE_SETTINGS")
        chmod 0600 "$CLAUDE_SETTINGS"
        if [ -n "${HOST_UID:-}" ] && [ "${HOST_UID:-0}" != "0" ]; then
            chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "$CLAUDE_SETTINGS" 2>/dev/null || true
        fi
    fi
    CLAUDE_STATE="$CLAUDE_DIR/state.json"
    if [ ! -s "$CLAUDE_STATE" ]; then
        (umask 077 && echo '{}' > "$CLAUDE_STATE")
        # Created here as root. The chown sweep below skips .claude's deep tree
        # once its root is host-owned (steady state), so hand this freshly
        # created file to the host UID now rather than relying on that sweep.
        if [ -n "${HOST_UID:-}" ] && [ "${HOST_UID:-0}" != "0" ]; then
            chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "$CLAUDE_STATE" 2>/dev/null || true
        fi
    fi
    if [ ! -L "$HOME_DIR/.claude.json" ] || [ "$(readlink -- "$HOME_DIR/.claude.json")" != "$CLAUDE_STATE" ]; then
        rm -f "$HOME_DIR/.claude.json"
        ln -s "$CLAUDE_STATE" "$HOME_DIR/.claude.json"
    fi
fi

# ── terminal type ─────────────────────────────────────────────────────────────
# The wrapper forwards the host's $TERM so capability negotiation matches the
# terminal actually on the other end of the tty (left alone, `docker run -it`
# defaults it to a bare `xterm`). The image carries ncurses-term, but it can't
# know every terminfo entry that exists, and an unrecognized $TERM makes ncurses
# programs fail outright rather than degrade — so fall back when the database
# has no match.
if [ -n "${TERM:-}" ] && command -v infocmp >/dev/null 2>&1 \
   && ! infocmp "$TERM" >/dev/null 2>&1; then
    echo "[entrypoint] no terminfo entry for TERM=$TERM; falling back to xterm-256color"
    export TERM=xterm-256color
fi

# ── timezone ──────────────────────────────────────────────────────────────────
# The wrapper forwards the host's zone as $TZ. Point /etc/localtime and
# /etc/timezone at it too, for anything that reads the system zone rather than
# the environment. A name tzdata doesn't know would silently read as UTC under
# a misleading label, so drop it instead.
if [ -n "${TZ:-}" ]; then
    if [ -f "/usr/share/zoneinfo/$TZ" ]; then
        ln -sf "/usr/share/zoneinfo/$TZ" /etc/localtime
        echo "$TZ" > /etc/timezone
    else
        echo "[entrypoint] unknown timezone TZ=$TZ; using UTC"
        unset TZ
    fi
fi

# ── opencode permission posture ───────────────────────────────────────────────
# The container already *is* the sandbox, so opencode shouldn't layer approval
# prompts on top — the same reasoning as IS_SANDBOX=1 for Claude and
# sandbox_mode=danger-full-access for Codex. Most of opencode's permissions
# already default to "allow"; `external_directory` doesn't, and it would prompt
# constantly here, since a jj workspace's base repo legitimately sits outside
# the project directory.
#
# Seed this into the container's *global* config rather than the managed layer
# maudebox generates: managed config outranks project config, so a per-project
# opencode.json could never tighten it back up. Written once, only when absent,
# and the file lives in the persistent config volume — edit it freely.
OPENCODE_CONFIG_FILE="$HOME_DIR/.config/opencode/opencode.json"
if [ -d "$(dirname "$OPENCODE_CONFIG_FILE")" ] && [ ! -e "$OPENCODE_CONFIG_FILE" ]; then
    cat > "$OPENCODE_CONFIG_FILE" <<'EOF'
{
  "$schema": "https://opencode.ai/config.json",
  "permission": "allow"
}
EOF
    # Created here as root. The chown sweep below skips a tree whose root is
    # already host-owned, so hand this file over now rather than relying on it.
    if [ -n "${HOST_UID:-}" ] && [ "${HOST_UID:-0}" != "0" ]; then
        chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "$OPENCODE_CONFIG_FILE" 2>/dev/null || true
    fi
fi

# ── SSH dir permissions ───────────────────────────────────────────────────────
# ~/.ssh is a maudebox-state subpath shared across all containers (keys
# generated or added inside one container are reused by the next). Docker
# creates the subpath dir mode 0755; OpenSSH wants 0700 — and refuses keys
# under StrictModes if the dir is group/world-writable. Tighten it on every
# launch while still root: cheap and idempotent.
if [ -d "$HOME_DIR/.ssh" ]; then
    chmod 700 "$HOME_DIR/.ssh"
fi

# ── FUSE device permissions ───────────────────────────────────────────────────
# Present only when the wrapper was asked for FUSE (`--fuse` / `fuse = true`),
# which passes `--device /dev/fuse`. Docker reproduces the host node's mode, and
# hosts that restrict it to root:root 0660 would leave the dropped-privilege
# user unable to open it — fusermount3 is setuid root, but the client process
# opens /dev/fuse itself. Widen it here while still root; the device is
# container-private, so this grants nothing beyond the capability already
# granted by --fuse.
if [ -c /dev/fuse ]; then
    chmod 666 /dev/fuse 2>/dev/null || true
fi

# ── Codex standalone install (for the `codex remote-control` daemon) ─────────
# `codex remote-control start` requires the standalone layout at
# $CODEX_HOME/packages/standalone/current/codex. $CODEX_HOME (=~/.codex) is the
# maudebox-state volume, empty on first launch, so point `current` at the image's
# /opt release — a symlink, not a ~336 MB copy. `releases/` stays a real dir in
# the volume so a daemon-side update can land there rather than failing against
# read-only /opt. Idempotent; runs as root before the Linux privilege drop, so
# the chown sweep below hands the new entries to the host UID.
if [ -d /opt/codex/packages/standalone ]; then
    CODEX_STD="$HOME_DIR/.codex/packages/standalone"
    if [ ! -e "$CODEX_STD/current" ]; then
        mkdir -p "$CODEX_STD/releases"
        ln -s /opt/codex/packages/standalone/current "$CODEX_STD/current"
    fi
fi

# ── /root/<basename> convenience symlink + initial cwd ───────────────────────
# The project (and any jj/git base repo) is bind-mounted at its host path so
# absolute paths in worktree/workspace metadata resolve. Also expose it as
# /root/<basename> for short cd's, and start the user's shell *inside* that
# symlink so $PWD shows the friendly path while the underlying filesystem is
# still the bind-mounted host path.
if [ -n "${HOST_PROJECT_DIR:-}" ]; then
    PROJECT_LINK="$HOME_DIR/$(basename "$HOST_PROJECT_DIR")"
    if [ "$PROJECT_LINK" != "$HOST_PROJECT_DIR" ] && [ ! -e "$PROJECT_LINK" ]; then
        ln -s "$HOST_PROJECT_DIR" "$PROJECT_LINK"
    fi
    if [ -d "$PROJECT_LINK" ]; then
        cd "$PROJECT_LINK"
    fi
fi

# ── terminal/pane title ───────────────────────────────────────────────────────
# Name the terminal after the maudebox instance (OSC 2) so a non-tmux terminal
# tab tracks the feature. prompt.sh re-asserts this on every interactive prompt;
# emitting it here also covers non-interactive launches (e.g. `maudebox . claude`)
# that never draw a bash prompt. Under tmux the window name (set host-side via
# `tmux rename-window`) is what the tab shows, not this.
if [ -n "${MAUDEBOX_INSTANCE:-}" ]; then
    printf $'\e]2;%s\e\\' "$MAUDEBOX_INSTANCE"
fi

# ── drop privileges (Linux) ───────────────────────────────────────────────────
# On Linux Docker, container UID 0 maps to host UID 0 through bind mounts, so
# any file the container writes into a bind-mounted host path lands as root on
# the host. The wrapper passes HOST_UID/HOST_GID on Linux so we can drop to
# those before exec'ing the user command. macOS/OrbStack root-squashes virtiofs
# and translates container-root↔host-user automatically, so the wrapper leaves
# these unset and we stay root.
if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ] && [ "$HOST_UID" != "0" ]; then
    # Java's user.home (and Python's Path.home(), Go's os.UserHomeDir(), etc.)
    # reads pw_dir from /etc/passwd by UID — not $HOME. Ensure the entry for
    # HOST_UID points at /root so Maven and friends agree with the rest of the
    # tooling about where ~ is. The noble base ships a `ubuntu` user at UID
    # 1000 with home /home/ubuntu, which is the most common collision.
    sed -i "/^[^:]*:[^:]*:${HOST_UID}:/d" /etc/passwd
    echo "host:x:${HOST_UID}:${HOST_GID}::/root:/bin/bash" >> /etc/passwd
    sed -i "/^[^:]*:[^:]*:${HOST_GID}:/d" /etc/group
    echo "host:x:${HOST_GID}:" >> /etc/group

    # `x` in /etc/passwd defers the password lookup to /etc/shadow. PAM's
    # account-management step (pam_unix.so account, pulled in by sudo via
    # common-account) reads shadow to validate the account isn't expired or
    # locked — and rejects the user with PAM_USER_UNKNOWN if there's no entry
    # at all. NOPASSWD in sudoers skips the *auth* step but not the *account*
    # step, so without a shadow entry every sudo invocation fails with
    # "account validation failure, is your account locked?". Write a locked-
    # password entry (`*` = no valid hash, can never log in via password) with
    # empty aging fields so the account never expires. Sudo's auth-bypass via
    # NOPASSWD then completes successfully.
    sed -i "/^host:/d" /etc/shadow
    echo 'host:*:::::::' >> /etc/shadow

    # Hand ownership of the writable trees to HOST_UID. Docker creates volumes
    # root-owned, and /root is root-owned from the image build, so without this
    # the dropped-privilege user can't write anything. -xdev keeps find from
    # crossing into bind-mounted host config (e.g. /root/.claude/CLAUDE.md,
    # which lives on a different fs and would refuse chown anyway). The
    # /maudebox/overlay-*/upper glob covers any per-overlay upper-layer volumes
    # mounted by the wrapper; nullglob keeps it harmless when no overlays active.
    #
    # Skip the recursive walk once a tree's root is already host-owned. On Linux
    # every file the dropped-privilege user writes — and every overlay copy-up —
    # lands host-owned, so the only root-owned entries are the Docker-created
    # volume mount points and the dirs this entrypoint mkdir's as root above,
    # all near the top. After the first launch the root dir is host-owned and a
    # `find` over the whole tree chowns nothing — but walking months of
    # accumulated ~/.claude session logs just to confirm that costs seconds
    # before the prompt. Recurse only when the
    # root isn't host-owned yet, which is exactly first launch when the tree is
    # still empty/tiny. /root itself is reset to root-ownership by every --rm
    # launch so it always recurses — cheap, since -xdev keeps it on the small
    # container rootfs and off the volume submounts underneath it.
    shopt -s nullglob

    # The auto-memory bind is nested at .claude/projects/<key>/memory.  When
    # Docker prepares a new nested mount target, it can create <key> as root
    # inside the already host-owned .claude volume.  Looking only at the
    # volume root below would then skip the ownership repair, leaving Claude
    # unable to create session state alongside memory.  Repair just the two
    # shallow directory levels on every launch; -xdev does not enter the
    # host-backed memory mount, and this stays cheap regardless of how much
    # session history the volume contains.
    if [ -d /root/.claude/projects ]; then
        find /root/.claude/projects -xdev -mindepth 0 -maxdepth 1 \
            \! -uid "$HOST_UID" \
            -exec chown -h "${HOST_UID}:${HOST_GID}" {} + 2>/dev/null || true
    fi

    for d in /maudebox/overlay-*/upper /root/.claude /root/.codex /root/.codex/app-server-control \
             /root/.config/gh /root/.config/opencode /root/.local/share/opencode \
             /root/.local/state/opencode /root/.cache/opencode /root/.ssh /root; do
        [ -e "$d" ] || continue
        [ "$(stat -c %u "$d" 2>/dev/null)" = "$HOST_UID" ] && continue
        find "$d" -xdev \! -uid "$HOST_UID" \
            -exec chown -h "${HOST_UID}:${HOST_GID}" {} + 2>/dev/null || true
    done
    shopt -u nullglob

    exec setpriv --reuid="$HOST_UID" --regid="$HOST_GID" --clear-groups -- "$@"
fi

exec "$@"
