#!/bin/sh
# Alpine VM bootstrap — runs on every boot inside the QEMU VM.
# Sets up root SSH access and installs essential packages.
# Connect via:  ssh root@localhost -p 2222
# The root password is generated per install by the app (Settings -> SSH
# access) and passed in through QEMU fw_cfg; see "Per-install SSH credentials".

echo "=== Alpine VM Bootstrap Starting ==="

# Remove slow Go CLI plugins immediately to prevent docker CLI from hanging on TCG CPU
rm -rf /usr/libexec/docker/cli-plugins 2>/dev/null || true

# Stop unconditional /sbin/init dockerd/containerd immediately when FastTrack is active
# so containerd does not burn TCG CPU for 9 minutes delaying api_server startup.
_early_mode="fasttrack"
if [ -f /etc/linxr_engine.mode ]; then
    _early_mode="$(tr -d '[:space:]' < /etc/linxr_engine.mode 2>/dev/null)"
fi
if [ "$_early_mode" != "docker" ]; then
    killall dockerd containerd 2>/dev/null || true
fi

# The API token comes from fw_cfg or the kernel command line. Older app
# versions also copied it through the shared folder; drop that copy.
if grep -q 'api_token=' /proc/cmdline 2>/dev/null; then
    rm -f /bootstrap/token 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Per-install SSH credentials (root password, host key, key-only login)
# ---------------------------------------------------------------------------
# The app generates a random root password per install, keeps it in Android
# Keystore and passes it in through QEMU fw_cfg (opt/root_password), like the
# API token. Base images built before this change shipped the same Dropbear
# host keys and the root/alpine password on every install: replace both here,
# early, so the shared password is valid for as short a time as possible.
# Base images built after it do the same in /sbin/init before Dropbear starts.
FW_CFG_DIR=/sys/firmware/qemu_fw_cfg/by_name/opt
[ -d "$FW_CFG_DIR" ] || modprobe qemu_fw_cfg 2>/dev/null || true
fw_cfg_read() {
    [ -r "$FW_CFG_DIR/$1/raw" ] && cat "$FW_CFG_DIR/$1/raw" 2>/dev/null
}

ROOT_PW="$(fw_cfg_read root_password)"
case "$ROOT_PW" in
    ''|*[!A-Za-z0-9]*)
        echo "WARN: no per-install root password in fw_cfg; the root password is unchanged"
        ;;
    *)
        if printf 'root:%s\n' "$ROOT_PW" | chpasswd 2>/dev/null; then
            echo "Root password set from fw_cfg (per install)."
        fi
        ;;
esac
unset ROOT_PW

DROPBEAR_DIR=/etc/dropbear
DROPBEAR_HOSTKEY="$DROPBEAR_DIR/dropbear_ed25519_host_key"
DROPBEAR_MARK="$DROPBEAR_DIR/.linxr_per_install"
DROPBEAR_ARGS_FILE=/run/linxr-dropbear.args
SSH_RESTART=0
if [ ! -f "$DROPBEAR_MARK" ] || [ ! -s "$DROPBEAR_HOSTKEY" ]; then
    mkdir -p "$DROPBEAR_DIR"
    # Remove the host keys baked into older base images (same on every install).
    rm -f "$DROPBEAR_DIR/dropbear_rsa_host_key" "$DROPBEAR_DIR/dropbear_ecdsa_host_key" \
          "$DROPBEAR_DIR/dropbear_dss_host_key" "$DROPBEAR_HOSTKEY"
    if dropbearkey -t ed25519 -f "$DROPBEAR_HOSTKEY" >/dev/null 2>&1; then
        touch "$DROPBEAR_MARK"
        SSH_RESTART=1
        echo "Generated a per-install Dropbear ed25519 host key."
    else
        echo "WARN: could not generate a Dropbear host key"
    fi
fi

DROPBEAR_ARGS="-E -p 22"
[ -s "$DROPBEAR_HOSTKEY" ] && DROPBEAR_ARGS="$DROPBEAR_ARGS -r $DROPBEAR_HOSTKEY"
# Key-only login: the app sets opt/ssh_key_only=1 only after it has stored a
# private key whose public half is in authorized_keys (Settings -> SSH access).
if [ "$(fw_cfg_read ssh_key_only)" = "1" ] && [ -s /root/.ssh/authorized_keys ]; then
    DROPBEAR_ARGS="$DROPBEAR_ARGS -s"
    echo "SSH password login disabled (key-only)."
fi

# Restart only the listening Dropbear; open sessions are separate processes
# and stay connected.
restart_dropbear() {
    pid="$(cat /var/run/dropbear.pid 2>/dev/null)"
    [ -n "$pid" ] || pid="$(pgrep -o -x dropbear 2>/dev/null)"
    if [ -n "$pid" ]; then
        kill "$pid" 2>/dev/null || true
        sleep 1
    fi
    # shellcheck disable=SC2086 # DROPBEAR_ARGS is a list of options
    /usr/sbin/dropbear $DROPBEAR_ARGS && echo "$DROPBEAR_ARGS" > "$DROPBEAR_ARGS_FILE"
}
if command -v dropbear >/dev/null 2>&1 && pgrep -x dropbear >/dev/null 2>&1; then
    if [ "$SSH_RESTART" -eq 1 ] || [ "$(cat "$DROPBEAR_ARGS_FILE" 2>/dev/null)" != "$DROPBEAR_ARGS" ]; then
        echo "Restarting Dropbear with: $DROPBEAR_ARGS"
        restart_dropbear
    fi
fi

# ---------------------------------------------------------------------------
# Network hardening & host configuration
# ---------------------------------------------------------------------------
grep -q "10.0.2.2" /etc/hosts 2>/dev/null || echo "10.0.2.2 android-host gateway" >> /etc/hosts

# ---------------------------------------------------------------------------
# Package mirror configuration (NEW-16)
# ---------------------------------------------------------------------------
# Use the Alpine branch the image was built from. Hard-coding v3.20 mixed
# 3.20 packages into images built from a newer release (build_qcow2.sh
# honours ALPINE_VERSION), which breaks apk dependency resolution.
ALPINE_BRANCH="v$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null)"
case "$ALPINE_BRANCH" in
    v[0-9]*.[0-9]*) ;;
    *) ALPINE_BRANCH="v3.20" ;;
esac
# Mirror chosen in Settings -> Package mirror, passed through QEMU fw_cfg
# (opt/apk_mirror). Only https URLs made of plain URL characters are used;
# anything else falls back to the Alpine CDN. apk verifies package
# signatures either way, but https keeps the package list private and
# stops a network attacker from serving stale indexes.
APK_MIRROR_DEFAULT="https://dl-cdn.alpinelinux.org/alpine"
APK_MIRROR="$(fw_cfg_read apk_mirror)"
case "$APK_MIRROR" in
    https://?*)
        case "$APK_MIRROR" in
            *[!A-Za-z0-9.:/_~-]*) APK_MIRROR="" ;;
        esac
        ;;
    *) APK_MIRROR="" ;;
esac
APK_MIRROR="${APK_MIRROR%/}"
[ -n "$APK_MIRROR" ] || APK_MIRROR="$APK_MIRROR_DEFAULT"
echo "apk mirror: $APK_MIRROR (${ALPINE_BRANCH})"
cat > /etc/apk/repositories <<REPOEOF
${APK_MIRROR}/${ALPINE_BRANCH}/main
${APK_MIRROR}/${ALPINE_BRANCH}/community
REPOEOF
sed -i 's/\r$//' /etc/apk/repositories 2>/dev/null || true

# Check if we need to install anything
NEEDS_INSTALL=0
if ! command -v resize2fs >/dev/null 2>&1; then
    NEEDS_INSTALL=1
fi
if ! command -v sshd >/dev/null 2>&1 && ! command -v dropbear >/dev/null 2>&1; then
    NEEDS_INSTALL=1
fi
if ! command -v sudo >/dev/null 2>&1; then
    NEEDS_INSTALL=1
fi
if ! command -v curl >/dev/null 2>&1; then
    NEEDS_INSTALL=1
fi

if [ "$NEEDS_INSTALL" -eq 1 ]; then
    apk --wait 600 update 2>/dev/null || true
    apk --wait 600 add --no-cache curl 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Expand filesystem to fill the virtual disk
# ---------------------------------------------------------------------------
# The base ext4 image is DISK_SIZE_GB (scripts/_build_rootfs.sh). When the
# user picks a larger disk in Settings, user.qcow2 is created at that size but
# the filesystem inside stays small. Decide by comparing sizes on every boot
# (not by a flag file, which older images shipped pre-set) and grow online in
# the background so boot is not delayed. Growing a mounted ext4 is safe.
# Old images may still carry the obsolete flag file; it is no longer used.
rm -f /etc/.disk_expanded 2>/dev/null || true
expand_rootfs() {
    dev=/dev/vda
    sectors=$(cat /sys/block/vda/size 2>/dev/null)
    if [ -n "$sectors" ]; then
        dev_bytes=$((sectors * 512))
    else
        dev_bytes=$(blockdev --getsize64 "$dev" 2>/dev/null)
    fi
    fs_info=$(tune2fs -l "$dev" 2>/dev/null || dumpe2fs -h "$dev" 2>/dev/null)
    blocks=$(printf '%s\n' "$fs_info" | awk -F: '/^Block count/ {gsub(/[ \t]/, "", $2); print $2}')
    bsize=$(printf '%s\n' "$fs_info" | awk -F: '/^Block size/ {gsub(/[ \t]/, "", $2); print $2}')
    for v in "$dev_bytes" "$blocks" "$bsize"; do
        case "$v" in
            ''|*[!0-9]*)
                echo "Disk size check skipped (dev=${dev_bytes:-?} blocks=${blocks:-?} bsize=${bsize:-?})"
                return 0
                ;;
        esac
    done
    fs_bytes=$((blocks * bsize))
    # Ignore differences under 64 MiB (ext4 metadata / rounding).
    if [ "$dev_bytes" -gt $((fs_bytes + 64 * 1024 * 1024)) ]; then
        echo "Growing root filesystem: $((fs_bytes / 1048576)) MiB -> $((dev_bytes / 1048576)) MiB (background, log: /var/log/resize.log)"
        (
            resize2fs "$dev" >/var/log/resize.log 2>&1
            df -h / >>/var/log/resize.log 2>&1
        ) &
    else
        echo "Root filesystem already fills the disk ($((fs_bytes / 1048576)) MiB)."
    fi
}
if ! command -v resize2fs >/dev/null 2>&1 || ! command -v tune2fs >/dev/null 2>&1; then
    apk --wait 600 add --no-cache e2fsprogs e2fsprogs-extra >/dev/null 2>&1 || true
fi
expand_rootfs

# ---------------------------------------------------------------------------
# Install and configure OpenSSH
# ---------------------------------------------------------------------------
if ! command -v sshd >/dev/null 2>&1 && ! command -v dropbear >/dev/null 2>&1; then
    echo "Installing openssh..."
    apk --wait 600 add --no-cache openssh
fi

if command -v sshd >/dev/null 2>&1; then
    # Generate host keys if missing
    if [ ! -f /etc/ssh/ssh_host_rsa_key ]; then
        ssh-keygen -A
    fi

    # Allow root login with password
    sed -i 's/#PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config
    sed -i 's/PermitRootLogin prohibit-password/PermitRootLogin yes/' /etc/ssh/sshd_config

    # Ensure the settings are present (append if not already set)
    grep -q "^PermitRootLogin yes" /etc/ssh/sshd_config \
        || echo "PermitRootLogin yes" >> /etc/ssh/sshd_config
    grep -q "^PasswordAuthentication yes" /etc/ssh/sshd_config \
        || echo "PasswordAuthentication yes" >> /etc/ssh/sshd_config

    # ---------------------------------------------------------------------------
    # SSH performance tuning for SLIRP/TCG environment
    # ---------------------------------------------------------------------------
    # UseDNS no:    Disables reverse DNS lookup on client IP.
    #               DEFAULT is "yes" — causes 2-5s delay per connection because
    #               the lookup goes through QEMU's single-threaded SLIRP DNS proxy.
    #               This is the SINGLE BIGGEST latency fix for terminal slowness.
    #
    # GSSAPIAuthentication no:  Disables Kerberos/GSSAPI auth negotiation.
    #               No GSSAPI libs on Alpine, so this just adds timeout delays.
    #
    # Compression no:  Disable SSH compression — all traffic is localhost, so
    #               compression just wastes emulated CPU cycles.
    #
    # ClientAliveInterval 15:   Sends keepalive every 15s to detect dead connections.
    #
    # MaxStartups 10:3:20:  Accept up to 10 unauthenticated connections before
    #               rate-limiting. Prevents drops when opening multiple tabs.
    #
    # LoginGraceTime 30:  Reduced from 120s — frees sshd resources faster.

    grep -q "^UseDNS" /etc/ssh/sshd_config \
        && sed -i 's/^UseDNS.*/UseDNS no/' /etc/ssh/sshd_config \
        || echo "UseDNS no" >> /etc/ssh/sshd_config

    grep -q "^GSSAPIAuthentication" /etc/ssh/sshd_config \
        && sed -i 's/^GSSAPIAuthentication.*/GSSAPIAuthentication no/' /etc/ssh/sshd_config \
        || echo "GSSAPIAuthentication no" >> /etc/ssh/sshd_config

    grep -q "^Compression" /etc/ssh/sshd_config \
        || echo "Compression no" >> /etc/ssh/sshd_config

    grep -q "^ClientAliveInterval" /etc/ssh/sshd_config \
        || echo "ClientAliveInterval 15" >> /etc/ssh/sshd_config

    grep -q "^MaxStartups" /etc/ssh/sshd_config \
        || echo "MaxStartups 10:3:20" >> /etc/ssh/sshd_config

    grep -q "^LoginGraceTime" /etc/ssh/sshd_config \
        || echo "LoginGraceTime 30" >> /etc/ssh/sshd_config

    echo "sshd performance tuning applied."
fi

# ---------------------------------------------------------------------------
# Network hardening for SLIRP user-mode networking (Issue #19)
# ---------------------------------------------------------------------------
# QEMU's SLIRP stack is single-threaded and drops packets under high
# concurrency (e.g. npm install opening 50+ parallel HTTP connections).
# These sysctl settings increase kernel-level buffers and tune TCP to
# be more resilient under software emulation (TCG) latency.
echo "Tuning network stack for SLIRP compatibility..."

# --- DNS resilience ---
# Fast Cloudflare DNS (1.1.1.1 / 1.0.0.1) with Google DNS (8.8.8.8 / 8.8.4.4) fallback.
cat > /etc/resolv.conf <<'DNSEOF'
nameserver 1.1.1.1
nameserver 1.0.0.1
nameserver 8.8.8.8
nameserver 8.8.4.4
options timeout:2 attempts:2
DNSEOF

# --- TCP buffer sizes ---
# Increase default and max socket buffer sizes.
# Alpine defaults (212992 bytes) are too small for bursty workloads
# over the virtio-net + SLIRP path. 4MB max / 1MB default handles npm.
sysctl -w net.core.rmem_max=4194304      2>/dev/null || true
sysctl -w net.core.wmem_max=4194304      2>/dev/null || true
sysctl -w net.core.rmem_default=1048576  2>/dev/null || true
sysctl -w net.core.wmem_default=1048576  2>/dev/null || true

# --- TCP auto-tuning range ---
# min=4KB, default=1MB, max=4MB (per-connection buffers)
sysctl -w net.ipv4.tcp_rmem="4096 1048576 4194304"  2>/dev/null || true
sysctl -w net.ipv4.tcp_wmem="4096 1048576 4194304"  2>/dev/null || true

# --- TCP timer tuning ---
# Reduce FIN_WAIT2 timeout — reclaims SLIRP connection slots 4x faster.
sysctl -w net.ipv4.tcp_fin_timeout=15          2>/dev/null || true

# Enable TCP window scaling and timestamps for better throughput
sysctl -w net.ipv4.tcp_window_scaling=1        2>/dev/null || true
sysctl -w net.ipv4.tcp_timestamps=1            2>/dev/null || true

# Lower keepalive — detect dead SLIRP connections faster
sysctl -w net.ipv4.tcp_keepalive_time=60       2>/dev/null || true
sysctl -w net.ipv4.tcp_keepalive_intvl=10      2>/dev/null || true
sysctl -w net.ipv4.tcp_keepalive_probes=5      2>/dev/null || true

# --- Connection tracking ---
# Increase conntrack table. SLIRP maps every guest TCP connection to
# a host socket; large npm installs can exhaust defaults.
sysctl -w net.netfilter.nf_conntrack_max=16384 2>/dev/null || true

# --- IPv6, MTU, and MSS tuning for mobile carrier & QEMU SLIRP ---
# QEMU SLIRP only routes IPv4. Dual-stack clients hang on IPv6 DNS/connect timeouts.
# Lowering MTU to 1200 prevents TLS Client Hello drops over cellular/Wi-Fi virtio paths.
sysctl -w net.ipv6.conf.all.disable_ipv6=1      2>/dev/null || true
sysctl -w net.ipv6.conf.default.disable_ipv6=1  2>/dev/null || true
sysctl -w net.ipv4.tcp_mtu_probing=2            2>/dev/null || true
ip link set eth0 mtu 1200                       2>/dev/null || true

# nftables MSS clamping and IPv6 immediate reject (idempotent across reboots)
nft add table ip filter 2>/dev/null || true
nft 'add chain ip filter output { type filter hook output priority 0 ; policy accept ; }' 2>/dev/null || true
if ! nft list chain ip filter output 2>/dev/null | grep -q "maxseg size set 1160"; then
    nft add rule ip filter output tcp flags syn tcp option maxseg size set 1160 2>/dev/null || true
fi

nft add table ip6 filter 2>/dev/null || true
nft 'add chain ip6 filter output { type filter hook output priority 0 ; policy accept ; }' 2>/dev/null || true
if ! nft list chain ip6 filter output 2>/dev/null | grep -q "reject"; then
    nft add rule ip6 filter output reject 2>/dev/null || true
fi

# --- Persist for subsequent boots ---
# Append once: this script runs on every boot and the root filesystem is
# persistent, so an unconditional append grew sysctl.conf on each boot.
grep -q '^# Linxr SLIRP network tuning' /etc/sysctl.conf 2>/dev/null || cat >> /etc/sysctl.conf <<'SYSEOF'
# Linxr SLIRP network tuning
net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
net.ipv4.tcp_mtu_probing=2
net.core.rmem_max=4194304
net.core.wmem_max=4194304
net.core.rmem_default=1048576
net.core.wmem_default=1048576
net.ipv4.tcp_rmem=4096 1048576 4194304
net.ipv4.tcp_wmem=4096 1048576 4194304
net.ipv4.tcp_fin_timeout=15
net.ipv4.tcp_window_scaling=1
net.ipv4.tcp_timestamps=1
net.ipv4.tcp_keepalive_time=60
net.ipv4.tcp_keepalive_intvl=10
net.ipv4.tcp_keepalive_probes=5
SYSEOF

echo "Network tuning applied."

# ---------------------------------------------------------------------------
# npm / Node.js retry configuration for SLIRP environments
# ---------------------------------------------------------------------------
# Even with TCP tuning, TCG's CPU overhead means npm's default 10-second
# fetch timeout can still expire under load. Pre-configure npm to retry
# more aggressively. Only runs if npm/Node.js is installed.
if command -v npm >/dev/null 2>&1 || [ -d /usr/lib/node_modules ]; then
    case "$APK_MIRROR" in
        *aliyun*|*tsinghua*|*tuna*)
            cat > /root/.npmrc <<'NPMEOF'
registry=https://registry.npmmirror.com
fetch-retry-maxtimeout=120000
fetch-retry-mintimeout=20000
fetch-retries=5
NPMEOF
            ;;
        *)
            cat > /root/.npmrc <<'NPMEOF'
fetch-retry-maxtimeout=120000
fetch-retry-mintimeout=20000
fetch-retries=5
NPMEOF
            ;;
    esac
    echo "npm retry config applied for SLIRP."
fi

# ---------------------------------------------------------------------------
# pip retry & mirror configuration (NEW-16)
# ---------------------------------------------------------------------------
if command -v pip >/dev/null 2>&1 || command -v pip3 >/dev/null 2>&1; then
    mkdir -p /root/.config/pip
    case "$APK_MIRROR" in
        *aliyun*|*tsinghua*|*tuna*)
            cat > /root/.config/pip/pip.conf <<'PIPEOF'
[global]
index-url = https://pypi.tuna.tsinghua.edu.cn/simple
trusted-host = pypi.tuna.tsinghua.edu.cn
timeout = 120
retries = 5
PIPEOF
            ;;
        *)
            cat > /root/.config/pip/pip.conf <<'PIPEOF'
[global]
timeout = 120
retries = 5
PIPEOF
            ;;
    esac
    echo "pip SLIRP retry config applied."
fi

# ---------------------------------------------------------------------------
# Install sudo
# ---------------------------------------------------------------------------
if ! command -v sudo >/dev/null 2>&1; then
    echo "Installing sudo..."
    apk --wait 600 add --no-cache sudo
fi

# Allow wheel group to use sudo without password
if ! grep -q "^%wheel" /etc/sudoers 2>/dev/null; then
    echo "%wheel ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers
fi

# ---------------------------------------------------------------------------
# Start SSH daemon
# ---------------------------------------------------------------------------
echo "Starting SSH daemon..."
if command -v sshd >/dev/null 2>&1; then
    /usr/sbin/sshd
    sleep 1
    if pgrep sshd >/dev/null 2>&1; then
        echo "=== OpenSSH is ready on port 22 ==="
    else
        echo "ERROR: sshd failed to start"
        exit 1
    fi
elif command -v dropbear >/dev/null 2>&1; then
    if pgrep dropbear >/dev/null 2>&1; then
        echo "=== Dropbear is already running on port 22 ==="
    else
        restart_dropbear
        sleep 1
        if pgrep dropbear >/dev/null 2>&1; then
            echo "=== Dropbear started on port 22 ==="
        else
            echo "ERROR: dropbear failed to start"
            exit 1
        fi
    fi
else
    echo "ERROR: No SSH daemon (sshd or dropbear) found"
    exit 1
fi

# ---------------------------------------------------------------------------
# Container Engine Setup: Dual-Mode (FastTrack crun vs. Docker Daemon)
# ---------------------------------------------------------------------------
# FastTrack (daemonless crun + podman) is the default runtime, keeping emulated
# CPU overhead at 0% when idle and starting containers in milliseconds.
# Standard Docker daemon is started on-demand only if configured or requested.
ENGINE_MODE="fasttrack"
if [ -f /etc/linxr_engine.mode ]; then
    ENGINE_MODE="$(cat /etc/linxr_engine.mode | tr -d '[:space:]')"
fi

# Ensure iptables symlinks point to xtables-nft-multi for both Podman and Docker
if [ ! -x /sbin/iptables ] || [ ! -e /sbin/iptables ]; then
    ln -sf /usr/sbin/xtables-nft-multi /sbin/iptables 2>/dev/null || true
    ln -sf /usr/sbin/xtables-nft-multi /usr/sbin/iptables 2>/dev/null || true
    ln -sf /usr/sbin/xtables-nft-multi /usr/bin/iptables 2>/dev/null || true
fi

# Ensure FastTrack tools exist
if ! command -v crun >/dev/null 2>&1 || ! command -v podman >/dev/null 2>&1; then
    echo "Installing FastTrack container tools (crun, podman)..."
    apk --wait 600 add --no-cache crun podman netavark 2>/dev/null || true
fi

if [ "$ENGINE_MODE" = "docker" ]; then
    echo "=== Starting Docker daemon (Docker mode active) ==="
    if command -v dockerd >/dev/null 2>&1; then
        rm -rf /usr/libexec/docker/cli-plugins 2>/dev/null || true
        mkdir -p /etc/docker
        cat > /etc/docker/daemon.json <<'DOCKEREOF'
{
  "storage-driver": "vfs",
  "iptables": false,
  "bridge": "none",
  "mtu": 1200,
  "dns": ["1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4"]
}
DOCKEREOF
        if pgrep dockerd >/dev/null 2>&1 && [ -S /var/run/docker.sock ]; then
            echo "=== Docker daemon is already running ==="
        else
            if [ ! -f /etc/docker/.initialized ]; then
                rm -rf /var/lib/docker/* 2>/dev/null || true
                touch /etc/docker/.initialized
            fi
            rm -f /var/run/docker.pid /var/run/docker/containerd/containerd.pid /run/containerd/containerd.sock /var/run/docker.sock
            if ! pgrep containerd >/dev/null 2>&1; then
                echo "Starting containerd daemon..."
                containerd >/var/log/containerd.log 2>&1 &
                for i in $(seq 1 15); do
                    if [ -S /run/containerd/containerd.sock ]; then break; fi
                    sleep 1
                done
            fi
            echo "Starting Docker daemon..."
            dockerd --containerd=/run/containerd/containerd.sock > /var/log/dockerd.log 2>&1 &
            for i in $(seq 1 20); do
                if [ -S /var/run/docker.sock ]; then
                    echo "Docker socket ready after ${i}s"
                    break
                fi
                sleep 1
            done
        fi
    fi
else
    echo "=== FastTrack Engine active: zero idle CPU overhead (crun + podman) ==="
    # Base images built before the fix for #29 still start dockerd from
    # /sbin/init; stop it so FastTrack really runs without the daemon.
    if pgrep -x dockerd >/dev/null 2>&1 || pgrep -x containerd >/dev/null 2>&1; then
        killall dockerd containerd 2>/dev/null || true
    fi
fi

# ---------------------------------------------------------------------------
# K3s Kubernetes TLS & client tuning (NEW-24)
# ---------------------------------------------------------------------------
# Under QEMU TCG, Go's TLS handshakes are slow enough to trip k3s' internal
# 10s mTLS timeouts. What this config actually does:
#   - restricts kube-apiserver to AES-GCM / ChaCha20 ECDHE cipher suites;
#   - disables the WatchList feature gate and API priority-and-fairness;
#   - sets GODEBUG=tlsmlkem=0 so Go skips the post-quantum ML-KEM key share.
# k3s still uses its default ECDSA P-256 certificates; no RSA certificates
# are generated (earlier comments and release notes claimed RSA 2048).
mkdir -p /etc/rancher/k3s
cat > /etc/rancher/k3s/config.yaml <<'K3SEOF'
write-kubeconfig-mode: "644"
kube-apiserver-arg:
  - "feature-gates=WatchList=false"
  - "enable-priority-and-fairness=false"
  - "tls-cipher-suites=TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305,TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305"
K3SEOF

# GODEBUG for the k3s server process itself: the OpenRC service written by
# the k3s installer sources /etc/rancher/k3s/k3s.env with allexport. The
# installer rewrites that file, so re-add the line on every boot rather than
# overwriting the file (it may hold K3S_* settings from the installer).
K3S_ENV_FILE=/etc/rancher/k3s/k3s.env
[ -f "$K3S_ENV_FILE" ] || { touch "$K3S_ENV_FILE"; chmod 600 "$K3S_ENV_FILE"; }
grep -q '^GODEBUG=' "$K3S_ENV_FILE" 2>/dev/null || echo 'GODEBUG=tlsmlkem=0' >> "$K3S_ENV_FILE"

# Same setting for kubectl and other Go clients started from login shells.
mkdir -p /etc/profile.d
cat > /etc/profile.d/k3s.sh <<'PROFEIO'
export GODEBUG="tlsmlkem=0"
PROFEIO
chmod +x /etc/profile.d/k3s.sh

# ---------------------------------------------------------------------------
# Start k3s again after a VM reboot
# ---------------------------------------------------------------------------
# The custom /sbin/init never runs OpenRC, so the k3s service the installer
# registered is not started on boot. Start the server here when k3s is
# installed and not already running, with the same environment file the
# OpenRC service uses (GODEBUG above) and the same --disable traefik choice
# when the installed service has it.
start_k3s() {
    K3S_BIN=/usr/local/bin/k3s
    [ -x "$K3S_BIN" ] || return 0
    if pgrep -f "k3s server" >/dev/null 2>&1; then
        echo "k3s server already running."
        return 0
    fi
    k3s_args="server"
    if grep -q "traefik" /etc/init.d/k3s 2>/dev/null; then
        k3s_args="$k3s_args --disable traefik"
    fi
    echo "Starting k3s ($k3s_args) in the background (log: /var/log/k3s.log)"
    (
        set -a
        # shellcheck disable=SC1090 # written by the k3s installer and above
        [ -f "$K3S_ENV_FILE" ] && . "$K3S_ENV_FILE"
        set +a
        # shellcheck disable=SC2086 # k3s_args is a list of options
        exec "$K3S_BIN" $k3s_args >>/var/log/k3s.log 2>&1
    ) &
}
start_k3s

# Install Linxr Virtual Desktop tool
if [ -f /bootstrap/linxr-desktop.sh ]; then
    cp /bootstrap/linxr-desktop.sh /usr/local/bin/linxr-desktop
    chmod +x /usr/local/bin/linxr-desktop
elif [ -f /mnt/sdcard/bootstrap/linxr-desktop.sh ]; then
    cp /mnt/sdcard/bootstrap/linxr-desktop.sh /usr/local/bin/linxr-desktop
    chmod +x /usr/local/bin/linxr-desktop
fi

echo "=== Bootstrap Complete ==="
