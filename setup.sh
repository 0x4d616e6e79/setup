#!/bin/bash
#
# Raspberry Pi OS Lite Configuration Script
# Configures a fresh Raspberry Pi OS Lite (64-bit) installation
#
# Usage: curl -fsSL https://raw.githubusercontent.com/0x4d616e6e79/setup/master/setup.sh | sudo bash
#        curl -fsSL https://raw.githubusercontent.com/0x4d616e6e79/setup/master/setup.sh | sudo bash -s -- --hostname mypi
#

set -euo pipefail

# =============================================================================
# CONFIGURATION
# =============================================================================

LOCALE="en_US.UTF-8"
TIMEZONE="America/Chicago"
WIFI_COUNTRY="US"
SSH_PUBLIC_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDnAsDLyZP/rvE1b7grIV/FytptctB7W8Z7z8SzNjiSP"

APT_PACKAGES=(
    build-essential
    cmake
    make
    gh
    rpi-connect-lite
    jq
    openjdk-21-jdk-headless
    tree
    vim
    git
    powerline
    powerline-gitstatus
    tmux
    curl
    wget
    unzip
)

# Never prompt: when piped from curl there is no terminal to answer on.
# Config files you have changed are kept.
export DEBIAN_FRONTEND=noninteractive
APT_OPTIONS=(
    -y
    -o Dpkg::Options::=--force-confdef
    -o Dpkg::Options::=--force-confold
    # Wait up to 10 minutes if another process is installing packages
    -o DPkg::Lock::Timeout=600
)

# 'apt-get update' ignores that timeout and fails at once if these are in use,
# also when Docker's installer runs it
APT_LOCKS=(
    /var/lib/apt/lists/lock
    /var/cache/apt/archives/lock
    /var/lib/dpkg/lock-frontend
    /var/lib/dpkg/lock
)

# =============================================================================
# GLOBAL VARIABLES
# =============================================================================

TARGET_USER="${SUDO_USER:-}"
TARGET_HOME=""
HOSTNAME_PARAM=""
TASKS_COMPLETED=0
TASKS_TOTAL=21
WARNINGS=()

# =============================================================================
# OUTPUT FUNCTIONS
# =============================================================================

log_header() {
    echo ""
    echo "============================================================================="
    echo " $1"
    echo "============================================================================="
}

log_task() {
    TASKS_COMPLETED=$((TASKS_COMPLETED + 1))
    echo ""
    echo "[$TASKS_COMPLETED/$TASKS_TOTAL] $1"
    echo "-----------------------------------------------------------------------------"
}

log_info() {
    echo "[INFO] $1"
}

log_success() {
    echo "[OK] $1"
}

log_warning() {
    echo "[WARN] $1"
    WARNINGS+=("$1")
}

log_error() {
    echo "[ERROR] $1" >&2
}

log_skip() {
    echo "[SKIP] $1 (already configured)"
}

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

check_idempotent() {
    # Returns 0 if action needed, 1 if already done
    local check_type="$1"
    shift

    case "$check_type" in
        file_exists)
            [[ ! -f "$1" ]]
            ;;
        file_contains)
            ! grep -qF "$2" "$1" 2>/dev/null
            ;;
        dir_exists)
            [[ ! -d "$1" ]]
            ;;
        package_installed)
            ! dpkg -l "$1" 2>/dev/null | grep -q "^ii"
            ;;
        command_exists)
            ! command -v "$1" &>/dev/null
            ;;
        user_in_group)
            ! id -nG "$1" 2>/dev/null | grep -qw "$2"
            ;;
        *)
            return 0
            ;;
    esac
}

run_as_user() {
    sudo -u "$TARGET_USER" "$@"
}

# The first boot and the daily update timers use apt too: wait up to 10 minutes
wait_for_apt() {
    command -v fuser &>/dev/null || return 0

    local waited=0
    while fuser -s "${APT_LOCKS[@]}" 2>/dev/null; do
        if [[ $waited -eq 0 ]]; then
            log_info "Waiting for another package installation to finish..."
        elif [[ $waited -ge 600 ]]; then
            log_warning "Another process has been using apt for 10 minutes, trying anyway"
            return 0
        fi
        sleep 5
        waited=$((waited + 5))
    done
}

# =============================================================================
# PRE-FLIGHT CHECKS
# =============================================================================

preflight_checks() {
    log_task "Running pre-flight checks"

    # Check if running as root
    if [[ $EUID -ne 0 ]]; then
        log_error "This script must be run as root (use sudo)"
        exit 1
    fi
    log_success "Running as root"

    # Check for SUDO_USER
    if [[ -z "$TARGET_USER" ]]; then
        log_error "Could not determine target user. Run with sudo, not as root directly."
        exit 1
    fi
    TARGET_HOME=$(eval echo "~$TARGET_USER")
    log_success "Target user: $TARGET_USER (home: $TARGET_HOME)"

    # Check for Raspberry Pi hardware
    if [[ -f /proc/device-tree/model ]]; then
        local pi_model
        pi_model=$(cat /proc/device-tree/model | tr -d '\0')
        if [[ "$pi_model" == *"Raspberry Pi"* ]]; then
            log_success "Detected: $pi_model"
        else
            log_warning "Unexpected hardware: $pi_model"
        fi
    else
        log_warning "Could not detect Raspberry Pi hardware"
    fi

    # Check for 64-bit architecture
    local arch
    arch=$(uname -m)
    if [[ "$arch" != "aarch64" ]]; then
        log_warning "Expected 64-bit (aarch64), found: $arch"
    else
        log_success "64-bit architecture confirmed (aarch64)"
    fi

    # Check disk space (need at least 2GB free)
    local free_space
    free_space=$(df / --output=avail -B1G | tail -1 | tr -d ' ')
    if [[ "$free_space" -lt 2 ]]; then
        log_error "Insufficient disk space (need at least 2GB free, have ${free_space}GB)"
        exit 1
    fi
    log_success "Disk space: ${free_space}GB available"
}

# =============================================================================
# PARSE ARGUMENTS
# =============================================================================

parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --hostname)
                HOSTNAME_PARAM="$2"
                shift 2
                ;;
            --hostname=*)
                HOSTNAME_PARAM="${1#*=}"
                shift
                ;;
            -h|--help)
                echo "Usage: sudo bash setup.sh [OPTIONS]"
                echo ""
                echo "Options:"
                echo "  --hostname NAME    Set the hostname (default: keep current or 'raspberrypi')"
                echo "  -h, --help         Show this help message"
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                exit 1
                ;;
        esac
    done
}

# =============================================================================
# TASK: SYSTEM UPDATE
# =============================================================================

task_system_update() {
    log_task "Updating system packages"

    log_info "Running apt update..."
    wait_for_apt
    apt-get update

    log_info "Running apt full-upgrade..."
    apt-get "${APT_OPTIONS[@]}" full-upgrade

    log_success "System packages updated"
}

# =============================================================================
# TASK: SET LOCALE
# =============================================================================

task_set_locale() {
    log_task "Setting locale to $LOCALE"

    local current_locale
    current_locale=$(localectl status 2>/dev/null | grep "System Locale" | cut -d= -f2 || echo "")

    if [[ "$current_locale" == "$LOCALE" ]]; then
        log_skip "Locale already set to $LOCALE"
        return
    fi

    # Generate locale
    sed -i "s/^# *$LOCALE/$LOCALE/" /etc/locale.gen
    locale-gen

    # Set locale
    update-locale LANG="$LOCALE" LC_ALL="$LOCALE"

    log_success "Locale set to $LOCALE"
}

# =============================================================================
# TASK: SET TIMEZONE
# =============================================================================

task_set_timezone() {
    log_task "Setting timezone to $TIMEZONE"

    local current_tz
    current_tz=$(timedatectl show --property=Timezone --value 2>/dev/null || echo "")

    if [[ "$current_tz" == "$TIMEZONE" ]]; then
        log_skip "Timezone already set to $TIMEZONE"
        return
    fi

    timedatectl set-timezone "$TIMEZONE"

    log_success "Timezone set to $TIMEZONE"
}

# =============================================================================
# TASK: SET HOSTNAME
# =============================================================================

task_set_hostname() {
    log_task "Configuring hostname"

    local current_hostname
    current_hostname=$(hostname)

    if [[ -n "$HOSTNAME_PARAM" ]]; then
        # Hostname provided as parameter
        if [[ "$current_hostname" == "$HOSTNAME_PARAM" ]]; then
            log_skip "Hostname already set to $HOSTNAME_PARAM"
            return
        fi
        hostnamectl set-hostname "$HOSTNAME_PARAM"
        sed -i "s/127.0.1.1.*/127.0.1.1\t$HOSTNAME_PARAM/" /etc/hosts
        log_success "Hostname set to $HOSTNAME_PARAM"
    elif [[ "$current_hostname" == "raspberrypi" ]]; then
        # Default hostname, no parameter provided
        log_warning "Hostname is 'raspberrypi' and no --hostname parameter provided"
        log_info "Keeping default hostname 'raspberrypi'"
    else
        # Custom hostname already set
        log_skip "Hostname already configured as '$current_hostname'"
    fi
}

# =============================================================================
# TASK: SET WIFI COUNTRY
# =============================================================================

task_set_wifi_country() {
    log_task "Setting WiFi country to $WIFI_COUNTRY"

    if command -v raspi-config &>/dev/null; then
        raspi-config nonint do_wifi_country "$WIFI_COUNTRY" 2>/dev/null || true
        log_success "WiFi country set to $WIFI_COUNTRY"
    else
        log_warning "raspi-config not found, skipping WiFi country"
    fi
}

# =============================================================================
# TASK: DISABLE PI INTERFACES
# =============================================================================

task_disable_interfaces() {
    log_task "Disabling unused Raspberry Pi interfaces"

    if ! command -v raspi-config &>/dev/null; then
        log_warning "raspi-config not found, skipping interface configuration"
        return
    fi

    # Disable SPI (0 = disable, 1 = enable for raspi-config)
    log_info "Disabling SPI..."
    raspi-config nonint do_spi 1 2>/dev/null || true

    # Disable I2C
    log_info "Disabling I2C..."
    raspi-config nonint do_i2c 1 2>/dev/null || true

    # Disable Serial Console
    log_info "Disabling Serial Console..."
    raspi-config nonint do_serial_cons 1 2>/dev/null || true

    # Disable Serial Hardware
    log_info "Disabling Serial Hardware..."
    raspi-config nonint do_serial_hw 1 2>/dev/null || true

    # Disable 1-Wire
    log_info "Disabling 1-Wire..."
    raspi-config nonint do_onewire 1 2>/dev/null || true

    # Ensure SSH is enabled (0 = enable)
    log_info "Ensuring SSH is enabled..."
    raspi-config nonint do_ssh 0 2>/dev/null || true

    log_success "Interfaces configured (SSH enabled, others disabled)"
}

# =============================================================================
# TASK: INSTALL APT PACKAGES
# =============================================================================

task_install_packages() {
    log_task "Installing apt packages"

    local packages_to_install=()

    for pkg in "${APT_PACKAGES[@]}"; do
        if check_idempotent package_installed "$pkg"; then
            packages_to_install+=("$pkg")
        else
            log_info "$pkg already installed"
        fi
    done

    if [[ ${#packages_to_install[@]} -eq 0 ]]; then
        log_skip "All packages already installed"
        return
    fi

    log_info "Installing: ${packages_to_install[*]}"
    apt-get "${APT_OPTIONS[@]}" install "${packages_to_install[@]}"

    log_success "Packages installed"
}

# =============================================================================
# TASK: ENABLE RASPBERRY PI CONNECT LITE
# =============================================================================

# Runs rpi-connect as the given user, with the environment needed to reach
# that user's services
rpi_connect_as() {
    local user="$1" runtime_dir
    shift
    runtime_dir="/run/user/$(id -u "$user")"
    sudo -u "$user" timeout 30 env \
        "XDG_RUNTIME_DIR=$runtime_dir" \
        "DBUS_SESSION_BUS_ADDRESS=unix:path=$runtime_dir/bus" \
        rpi-connect "$@" 2>&1 < /dev/null
}

rpi_connect_signed_in() {
    local status
    status=$(rpi_connect_as "$1" status) || return 1
    [[ "$status" == *"Signed in: yes"* ]]
}

# Connect should run as the target user only, so turn it off for other accounts
rpi_connect_disable_others() {
    local owner status
    for owner in $(ps -C rpi-connectd -o user:32= | sort -u); do
        if [[ "$owner" == "$TARGET_USER" || "$owner" == "root" ]]; then
            continue
        fi

        status=$(rpi_connect_as "$owner" status) || status=""

        # Don't cut off the only working remote access
        if [[ "$status" == *"Signed in: yes"* ]] && ! rpi_connect_signed_in "$TARGET_USER"; then
            log_warning "rpi-connect was left on for $owner, because $TARGET_USER is not signed in yet. Sign in as $TARGET_USER, then run this script again"
            continue
        fi

        # This script may be running in one of those sessions
        if [[ "$status" =~ \(([0-9]+)\ sessions?\ active\) && "${BASH_REMATCH[1]}" -gt 0 ]]; then
            log_warning "rpi-connect was left on for $owner, because it has a remote session open. Close it, then run this script again over SSH"
            continue
        fi

        if rpi_connect_as "$owner" off; then
            log_success "rpi-connect turned off for $owner"
        else
            log_warning "Could not turn off rpi-connect for $owner. Log in as $owner and run 'rpi-connect off'"
        fi
    done
}

task_enable_rpi_connect() {
    log_task "Enabling Raspberry Pi Connect LITE"

    # Connect is a per-user service, so it needs the user's own systemd
    # instance. Lingering starts that now and keeps it running when logged out.
    if [[ "$(loginctl show-user "$TARGET_USER" --property=Linger 2>/dev/null)" != "Linger=yes" ]]; then
        loginctl enable-linger "$TARGET_USER"
        log_success "Linger enabled for $TARGET_USER"
    else
        log_skip "Linger already enabled for $TARGET_USER"
    fi

    local runtime_dir
    runtime_dir="/run/user/$(id -u "$TARGET_USER")"

    local _
    for _ in {1..10}; do
        [[ -S "$runtime_dir/bus" ]] && break
        sleep 1
    done

    if rpi_connect_signed_in "$TARGET_USER"; then
        log_skip "rpi-connect is on and signed in"
        rpi_connect_disable_others
        return
    fi

    if ! rpi_connect_as "$TARGET_USER" on; then
        log_warning "Could not enable rpi-connect. Log in as $TARGET_USER and run 'rpi-connect on'"
        return
    fi
    log_success "rpi-connect enabled for $TARGET_USER"

    # A device set up in Raspberry Pi Imager signs itself in once Connect is
    # running, so give it time before asking for a manual sign-in
    log_info "Waiting up to 30 seconds for rpi-connect to sign in..."
    for _ in {1..10}; do
        if rpi_connect_signed_in "$TARGET_USER"; then
            log_success "rpi-connect is signed in"
            rpi_connect_disable_others
            return
        fi
        sleep 3
    done
    log_warning "rpi-connect is not signed in. Run 'rpi-connect signin' as $TARGET_USER (without sudo)"
    rpi_connect_disable_others
}

# =============================================================================
# TASK: CONFIGURE SSH
# =============================================================================

task_configure_ssh() {
    log_task "Configuring SSH"

    local ssh_dir="$TARGET_HOME/.ssh"
    local auth_keys="$ssh_dir/authorized_keys"
    local sshd_config="/etc/ssh/sshd_config"

    # Create .ssh directory
    if check_idempotent dir_exists "$ssh_dir"; then
        mkdir -p "$ssh_dir"
        chown "$TARGET_USER:$TARGET_USER" "$ssh_dir"
    fi
    chmod 700 "$ssh_dir"

    # Add SSH public key
    if check_idempotent file_contains "$auth_keys" "$SSH_PUBLIC_KEY"; then
        echo "$SSH_PUBLIC_KEY" >> "$auth_keys"
        log_success "SSH public key added"
    else
        log_info "SSH public key already present"
    fi
    chown "$TARGET_USER:$TARGET_USER" "$auth_keys"
    chmod 600 "$auth_keys"

    # Harden SSH configuration
    log_info "Hardening SSH configuration..."

    # Backup original if not already backed up
    if [[ ! -f "${sshd_config}.original" ]]; then
        cp "$sshd_config" "${sshd_config}.original"
    fi

    # Disable root login
    sed -i 's/^#*PermitRootLogin.*/PermitRootLogin no/' "$sshd_config"
    if ! grep -q "^PermitRootLogin" "$sshd_config"; then
        echo "PermitRootLogin no" >> "$sshd_config"
    fi

    # Disable password authentication
    sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' "$sshd_config"
    if ! grep -q "^PasswordAuthentication" "$sshd_config"; then
        echo "PasswordAuthentication no" >> "$sshd_config"
    fi

    # Disable empty passwords
    sed -i 's/^#*PermitEmptyPasswords.*/PermitEmptyPasswords no/' "$sshd_config"
    if ! grep -q "^PermitEmptyPasswords" "$sshd_config"; then
        echo "PermitEmptyPasswords no" >> "$sshd_config"
    fi

    # sshd uses the first value it reads, and files in sshd_config.d are read
    # before the main file. cloud-init writes 50-cloud-init.conf there, so ours
    # has to sort ahead of it.
    local dropin="/etc/ssh/sshd_config.d/00-setup.conf"
    mkdir -p "$(dirname "$dropin")"
    cat > "$dropin" << 'SSHD_EOF'
# Written by the Raspberry Pi setup script
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
SSHD_EOF
    chmod 644 "$dropin"

    # Check the configuration before restarting, so a mistake can't lock us out
    if ! sshd -t; then
        rm -f "$dropin"
        log_error "Invalid SSH configuration, SSH was not restarted"
        exit 1
    fi
    systemctl restart ssh

    local effective
    effective=$(sshd -T)
    if grep -qx "passwordauthentication no" <<< "$effective"; then
        log_success "SSH configured and hardened"
    else
        log_warning "SSH still accepts passwords. Check /etc/ssh/sshd_config.d"
    fi
}

# =============================================================================
# TASK: CONFIGURE SUDO
# =============================================================================

task_configure_sudo() {
    log_task "Configuring sudo to require password"

    # Without a usable password, requiring one would remove all sudo access
    local password_state
    password_state=$(passwd -S "$TARGET_USER" | awk '{print $2}')
    if [[ "$password_state" != "P" ]]; then
        log_warning "$TARGET_USER has no password, so sudo was left unchanged. Run 'sudo passwd $TARGET_USER', then run this script again"
        return
    fi

    # Make sure sudo access doesn't depend on the files removed below
    if check_idempotent user_in_group "$TARGET_USER" "sudo"; then
        usermod -aG sudo "$TARGET_USER"
        log_info "Added $TARGET_USER to sudo group"
    fi

    # Raspberry Pi OS uses *nopasswd*, cloud-init uses 90-cloud-init-users
    local f
    for f in /etc/sudoers.d/*nopasswd* /etc/sudoers.d/90-cloud-init-users; do
        if [[ -f "$f" ]]; then
            rm -f "$f"
            log_info "Removed $f"
        fi
    done

    local rules
    rules=$(sudo -l -U "$TARGET_USER")
    if [[ "$rules" == *NOPASSWD* ]]; then
        log_warning "Some sudo commands still need no password. Check 'sudo -l'"
    else
        log_success "Sudo configured to require password"
    fi
}

# =============================================================================
# TASK: CONFIGURE BASHRC
# =============================================================================

task_configure_bashrc() {
    log_task "Configuring .bashrc"

    local bashrc="$TARGET_HOME/.bashrc"
    local marker="# === Raspberry Pi Setup Script Additions ==="

    if grep -qF "$marker" "$bashrc" 2>/dev/null; then
        log_skip ".bashrc already configured"
        return
    fi

    cat >> "$bashrc" << 'BASHRC_EOF'

# === Raspberry Pi Setup Script Additions ===
if [ -f /usr/share/powerline/bindings/bash/powerline.sh ]; then
  source /usr/share/powerline/bindings/bash/powerline.sh
fi
export GRADLE_HOME=$HOME/gradle
export PATH=$PATH:$HOME/gradle/bin:$HOME/bin:$HOME/.local/bin
# === End Raspberry Pi Setup Script Additions ===
BASHRC_EOF

    chown "$TARGET_USER:$TARGET_USER" "$bashrc"

    log_success ".bashrc configured"
}

# =============================================================================
# TASK: CONFIGURE TMUX
# =============================================================================

task_configure_tmux() {
    log_task "Configuring tmux for Claude Code"

    local tmux_conf="$TARGET_HOME/.tmux.conf"
    local marker="# === Raspberry Pi Setup Script Additions ==="

    if grep -qF "$marker" "$tmux_conf" 2>/dev/null; then
        log_skip ".tmux.conf already configured"
        return
    fi

    # Appended, so settings you already have are kept.
    # From https://code.claude.com/docs/en/terminal-config#configure-tmux
    run_as_user tee -a "$tmux_conf" > /dev/null << 'TMUX_EOF'

# === Raspberry Pi Setup Script Additions ===
# Let Claude Code's desktop notifications reach the outer terminal
set -g allow-passthrough on
set -g focus-events on
# Let Claude Code tell Shift+Enter (new line) from Enter (submit)
set -s extended-keys on
set -as terminal-features 'xterm*:extkeys'
# === End Raspberry Pi Setup Script Additions ===
TMUX_EOF
    log_success ".tmux.conf configured"

    # A running server only reads the file when told to
    if run_as_user tmux list-sessions &>/dev/null; then
        if run_as_user tmux source-file "$tmux_conf"; then
            log_info "Loaded into the running tmux. Detach, attach again and restart Claude Code to use it"
        else
            log_warning "Could not load $tmux_conf into the running tmux. Check the file for errors"
        fi
    fi
}

# =============================================================================
# TASK: INSTALL GITCONFIG
# =============================================================================

task_install_gitconfig() {
    log_task "Installing .gitconfig"

    local gitconfig="$TARGET_HOME/.gitconfig"

    if [[ -f "$gitconfig" ]]; then
        log_skip ".gitconfig already exists"
        return
    fi

    cat > "$gitconfig" << 'GITCONFIG_EOF'
[user]
	name = Manny Peterson
	email = 12462046+0x4d616e6e79@users.noreply.github.com
[core]
	eol = lf
[init]
	defaultBranch = master
[pull]
	rebase = false
[credential "https://github.com"]
	helper =
	helper = !/usr/bin/gh auth git-credential
GITCONFIG_EOF

    chown "$TARGET_USER:$TARGET_USER" "$gitconfig"

    log_success ".gitconfig installed"
}

# =============================================================================
# TASK: INSTALL SERVICE MANAGER
# =============================================================================

task_install_service_manager() {
    log_task "Installing Service Manager (sm)"

    local bin_dir="$TARGET_HOME/bin"
    local sm_script="$bin_dir/sm"

    # Create bin directory
    if check_idempotent dir_exists "$bin_dir"; then
        mkdir -p "$bin_dir"
        chown "$TARGET_USER:$TARGET_USER" "$bin_dir"
    fi

    # Write the service manager script
    cat > "$sm_script" << 'SM_EOF'
#!/bin/bash
#
# Service Manager Script
# Easily start, stop, and check status of various services
#
# Usage: sm [--verbose] <service> <action>
#        sm list
#        sm help
#

set -euo pipefail

# =============================================================================
# GLOBAL CONFIGURATION
# =============================================================================

VERBOSE=false
POSTGRES_CONTAINER="postgres"
POSTGRES_VOLUME="postgres-data"
POSTGRES_PASSWORD_FILE="$HOME/.config/sm/postgres-password"
GRADLE_HOME="$HOME/gradle"

# Service registry (associative arrays)
declare -A SERVICE_DISPLAY_NAMES
declare -A SERVICE_START_CMDS
declare -A SERVICE_STOP_CMDS
declare -A SERVICE_STATUS_CMDS
declare -A SERVICE_INFO_FUNCS
declare -A SERVICE_CUSTOM_FUNCS

# =============================================================================
# STANDARDIZED OUTPUT FUNCTIONS
# =============================================================================

log_action() {
    echo "⟳ $1..."
}

log_success() {
    echo "✓ $1"
}

log_error() {
    echo "✗ $1" >&2
}

log_status_running() {
    echo "● $1: running"
}

log_status_stopped() {
    echo "○ $1: stopped"
}

log_status_not_found() {
    echo "○ $1: not found"
}

indent_output() {
    sed 's/^/  /'
}

# =============================================================================
# COMMAND EXECUTION WITH STANDARDIZED OUTPUT
# =============================================================================

execute_command() {
    local action=$1
    local service=$2
    local cmd=$3

    if [[ "$VERBOSE" == "true" ]]; then
        # Verbose mode: show all output
        eval "$cmd"
        return $?
    else
        # Normal mode: capture and suppress output
        local output
        if output=$(eval "$cmd" 2>&1); then
            return 0
        else
            # On error, show the captured output (if any)
            if [[ -n "$output" ]]; then
                echo "$output" | indent_output
            fi
            return 1
        fi
    fi
}

# =============================================================================
# SERVICE REGISTRATION HELPER
# =============================================================================

register_service() {
    local name=$1
    local display_name=$2
    shift 2

    SERVICE_DISPLAY_NAMES[$name]=$display_name

    # Parse remaining arguments
    while [[ $# -gt 0 ]]; do
        case $1 in
            start_cmd=*)
                SERVICE_START_CMDS[$name]="${1#*=}"
                ;;
            stop_cmd=*)
                SERVICE_STOP_CMDS[$name]="${1#*=}"
                ;;
            status_cmd=*)
                SERVICE_STATUS_CMDS[$name]="${1#*=}"
                ;;
            info_func=*)
                SERVICE_INFO_FUNCS[$name]="${1#*=}"
                ;;
            custom_func=*)
                SERVICE_CUSTOM_FUNCS[$name]="${1#*=}"
                ;;
        esac
        shift
    done
}

# =============================================================================
# SERVICE DEFINITIONS
# Add new services using register_service() - it's that simple!
# =============================================================================

# Start PostgreSQL, creating the container on first use
_postgres_start() {
    if docker container inspect "$POSTGRES_CONTAINER" &>/dev/null; then
        docker start "$POSTGRES_CONTAINER"
        return
    fi

    # The password is generated once and reused if the container is recreated
    if [[ ! -s "$POSTGRES_PASSWORD_FILE" ]]; then
        mkdir -p "$(dirname "$POSTGRES_PASSWORD_FILE")" || return 1
        (umask 077 && od -An -N16 -tx1 /dev/urandom | tr -d ' \n' > "$POSTGRES_PASSWORD_FILE") || return 1
    fi

    # Only reachable from this machine; use an SSH tunnel for remote access
    docker run -d \
        --name "$POSTGRES_CONTAINER" \
        --restart unless-stopped \
        -e POSTGRES_PASSWORD="$(cat "$POSTGRES_PASSWORD_FILE")" \
        -p 127.0.0.1:5432:5432 \
        -v "$POSTGRES_VOLUME:/var/lib/postgresql" \
        postgres:latest
}

# Custom function for PostgreSQL info
_postgres_info() {
    # Ask the container, since older ones predate the password file
    local password
    password=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$POSTGRES_CONTAINER" 2>/dev/null | sed -n 's/^POSTGRES_PASSWORD=//p') || true
    if [[ -z "$password" ]]; then
        log_error "PostgreSQL has not been created yet"
        echo "Run 'sm postgres start' first"
        exit 1
    fi

    echo "Connection Details:"
    echo "  Host: localhost"
    echo "  Port: 5432"
    echo "  User: postgres"
    echo "  Password: $password"
    echo "  Database: postgres"
    echo ""
    echo "Connection String:"
    echo "  postgresql://postgres:${password}@localhost:5432/postgres"
}

# Custom function for PostgreSQL query
_postgres_query() {
    if ! docker ps --format '{{.Names}}' | grep -q "^${POSTGRES_CONTAINER}$" 2>/dev/null; then
        log_error "PostgreSQL container is not running"
        echo "Run 'sm postgres start' first"
        exit 1
    fi

    if [[ $# -eq 0 ]]; then
        log_error "No query provided"
        echo "Usage: sm postgres query <SQL query>"
        exit 1
    fi

    local query="$*"
    docker exec "$POSTGRES_CONTAINER" psql -U postgres -c "$query"
}

# --- Register PostgreSQL Service ---
register_service "postgres" "PostgreSQL" \
    start_cmd="_postgres_start" \
    stop_cmd="docker stop '$POSTGRES_CONTAINER'" \
    status_cmd="docker ps -q -f name='^${POSTGRES_CONTAINER}\$' | grep ." \
    info_func="_postgres_info" \
    custom_func="_postgres_query"

# --- Register Gradle Service ---
register_service "gradle" "Gradle Daemon" \
    start_cmd="'$GRADLE_HOME/bin/gradle' --daemon --quiet" \
    stop_cmd="'$GRADLE_HOME/bin/gradle' --stop" \
    status_cmd="'$GRADLE_HOME/bin/gradle' --status | grep -q 'IDLE\|BUSY'"

# =============================================================================
# TEMPLATE FOR NEW SERVICES
# =============================================================================
#
# Adding a new service is as simple as calling register_service():
#
# register_service "myservice" "My Service" \
#     start_cmd="systemctl start myservice" \
#     stop_cmd="systemctl stop myservice" \
#     status_cmd="systemctl is-active myservice"
#
# Optional: Add custom functions for 'info' or special actions:
#
# _myservice_info() {
#     echo "Service details here"
# }
#
# register_service "myservice" "My Service" \
#     start_cmd="..." \
#     stop_cmd="..." \
#     status_cmd="..." \
#     info_func="_myservice_info"
#

# =============================================================================
# SYSTEM CHECK FUNCTION
# =============================================================================

system_check() {
    # Ensure sudo credentials are cached
    log_action "Verifying sudo access"
    if ! sudo -v; then
        log_error "sudo access required"
        exit 1
    fi
    log_success "sudo access confirmed"

    echo ""

    # APT maintenance sequence
    log_action "Updating package lists"
    if sudo apt update; then
        log_success "Package lists updated"
    else
        log_error "Failed to update package lists"
        exit 1
    fi

    echo ""

    log_action "Upgrading packages"
    if sudo apt full-upgrade -y; then
        log_success "Packages upgraded"
    else
        log_error "Failed to upgrade packages"
        exit 1
    fi

    echo ""

    log_action "Cleaning package cache"
    if sudo apt clean; then
        log_success "Package cache cleaned"
    else
        log_error "Failed to clean package cache"
        exit 1
    fi

    echo ""

    log_action "Removing unused packages"
    if sudo apt autoremove -y; then
        log_success "Unused packages removed"
    else
        log_error "Failed to remove unused packages"
        exit 1
    fi

    echo ""

    # rpi-connect status check
    local connect_user="$USER"
    local connect_dir
    connect_dir="/run/user/$(id -u "$connect_user")"

    log_action "Checking rpi-connect status for $connect_user"
    local rpi_status
    if ! rpi_status=$(sudo -u "$connect_user" timeout 10 env \
        "XDG_RUNTIME_DIR=$connect_dir" \
        "DBUS_SESSION_BUS_ADDRESS=unix:path=$connect_dir/bus" \
        rpi-connect status 2>&1); then
        log_error "Failed to get rpi-connect status"
        echo "$rpi_status" | indent_output
        exit 1
    fi

    local rpi_ok=true

    if ! echo "$rpi_status" | grep -q "Signed in: yes"; then
        log_error "rpi-connect: not signed in"
        rpi_ok=false
    fi

    if ! echo "$rpi_status" | grep -q "Subscribed to events: yes"; then
        log_error "rpi-connect: not subscribed to events"
        rpi_ok=false
    fi

    if ! echo "$rpi_status" | grep -q "Remote shell: allowed"; then
        log_error "rpi-connect: remote shell not allowed"
        rpi_ok=false
    fi

    if [[ "$rpi_ok" == "true" ]]; then
        log_success "rpi-connect status OK"
    else
        echo "Current status:"
        echo "$rpi_status" | indent_output
        exit 1
    fi

    echo ""

    # Linger check
    log_action "Checking linger status"
    if loginctl show-user "$connect_user" --property=Linger 2>/dev/null | grep -q "Linger=yes"; then
        log_success "Linger is enabled for $connect_user"
    else
        log_error "Linger is not enabled for $connect_user"
        echo "  Enable with: sudo loginctl enable-linger $connect_user"
        exit 1
    fi

    echo ""
    log_success "All system checks passed"
}

# =============================================================================
# CORE FUNCTIONS (Do not modify unless adding new actions)
# =============================================================================

list_services() {
    echo "Available services:"
    for service in "${!SERVICE_DISPLAY_NAMES[@]}"; do
        echo "  - $service (${SERVICE_DISPLAY_NAMES[$service]})"
    done | sort
}

show_help() {
    cat << 'EOF'
Service Manager (sm) - Control your services easily

USAGE:
    sm [--verbose] <service> <action>
    sm <command>

OPTIONS:
    --verbose, -v   Show detailed output from service commands (useful for debugging)

ACTIONS:
    start       Start the specified service
    stop        Stop the specified service
    status      Check the status of the specified service
    info        Show connection details (service-specific)
    query       Run a SQL query (postgres only)

COMMANDS:
    check       Run system maintenance (apt updates) and verify rpi-connect/linger
    list        List all available services
    help        Show this help message

EXAMPLES:
    sm check                      # Run system maintenance and checks
    sm postgres start
    sm postgres status
    sm --verbose postgres start   # Show full docker output
    sm postgres info              # Show connection details
    sm postgres query "SELECT version();"
    sm gradle stop
    sm list

ADDING NEW SERVICES:
    Simply add a register_service() call in the SERVICE DEFINITIONS section:

    register_service "myservice" "My Service" \
        start_cmd="systemctl start myservice" \
        stop_cmd="systemctl stop myservice" \
        status_cmd="systemctl is-active myservice"

EOF
}

run_action() {
    local service="$1"
    local action="$2"
    shift 2  # Remove service and action from args

    # Check if service exists
    if [[ -z "${SERVICE_DISPLAY_NAMES[$service]:-}" ]]; then
        log_error "Unknown service '$service'"
        echo "Run 'sm list' to see available services"
        exit 1
    fi

    local display_name="${SERVICE_DISPLAY_NAMES[$service]}"

    case "$action" in
        start)
            if [[ -z "${SERVICE_START_CMDS[$service]:-}" ]]; then
                log_error "Start action not supported for $service"
                exit 1
            fi

            log_action "Starting $display_name"
            if execute_command "start" "$service" "${SERVICE_START_CMDS[$service]}"; then
                log_success "$display_name started successfully"
            else
                log_error "Failed to start $display_name"
                exit 1
            fi
            ;;

        stop)
            if [[ -z "${SERVICE_STOP_CMDS[$service]:-}" ]]; then
                log_error "Stop action not supported for $service"
                exit 1
            fi

            log_action "Stopping $display_name"
            if execute_command "stop" "$service" "${SERVICE_STOP_CMDS[$service]}"; then
                log_success "$display_name stopped successfully"
            else
                log_error "Failed to stop $display_name"
                exit 1
            fi
            ;;

        status)
            if [[ -z "${SERVICE_STATUS_CMDS[$service]:-}" ]]; then
                log_error "Status action not supported for $service"
                exit 1
            fi

            if execute_command "status" "$service" "${SERVICE_STATUS_CMDS[$service]}"; then
                log_status_running "$display_name"
            else
                log_status_stopped "$display_name"
            fi
            ;;

        info)
            if [[ -n "${SERVICE_INFO_FUNCS[$service]:-}" ]]; then
                echo "$display_name Information:"
                ${SERVICE_INFO_FUNCS[$service]}
            else
                log_error "Info action not supported for $service"
                exit 1
            fi
            ;;

        query)
            # Special case for postgres query command
            if [[ "$service" == "postgres" && -n "${SERVICE_CUSTOM_FUNCS[$service]:-}" ]]; then
                ${SERVICE_CUSTOM_FUNCS[$service]} "$@"
            else
                log_error "Action '$action' not supported for $service"
                exit 1
            fi
            ;;

        *)
            log_error "Invalid action '$action'"
            echo "Valid actions: start, stop, status, info, query"
            exit 1
            ;;
    esac
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    # Parse --verbose flag
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --verbose|-v)
                VERBOSE=true
                shift
                ;;
            *)
                break
                ;;
        esac
    done

    if [[ $# -eq 0 ]]; then
        show_help
        exit 0
    fi

    case "$1" in
        check)
            system_check
            ;;
        list)
            list_services
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            if [[ $# -lt 2 ]]; then
                log_error "Missing action"
                echo "Usage: sm [--verbose] <service> <action>"
                echo "Run 'sm help' for more information"
                exit 1
            fi

            local service="$1"
            local action="$2"
            shift 2  # Remove service and action, keep remaining args

            # Validate action
            case "$action" in
                start|stop|status|info|query)
                    run_action "$service" "$action" "$@"
                    ;;
                *)
                    log_error "Invalid action '$action'"
                    echo "Valid actions: start, stop, status, info, query"
                    exit 1
                    ;;
            esac
            ;;
    esac
}

main "$@"
SM_EOF

    chown "$TARGET_USER:$TARGET_USER" "$sm_script"
    chmod 770 "$sm_script"

    log_success "Service Manager installed to $sm_script"
}

# =============================================================================
# TASK: INSTALL DOCKER
# =============================================================================

task_install_docker() {
    log_task "Installing Docker"

    if command -v docker &>/dev/null; then
        log_skip "Docker already installed"
    else
        log_info "Downloading Docker installation script..."
        curl -fsSL https://get.docker.com -o /tmp/install-docker.sh

        log_info "Running Docker installation..."
        wait_for_apt
        sh /tmp/install-docker.sh

        rm -f /tmp/install-docker.sh
        log_success "Docker installed"
    fi

    # Add user to docker group
    if check_idempotent user_in_group "$TARGET_USER" "docker"; then
        usermod -aG docker "$TARGET_USER"
        log_success "Added $TARGET_USER to docker group"
    else
        log_info "$TARGET_USER already in docker group"
    fi

    # Enable Docker service
    systemctl enable docker
    systemctl start docker

    log_success "Docker configured"
}

# =============================================================================
# TASK: INSTALL GRADLE
# =============================================================================

task_install_gradle() {
    log_task "Installing Gradle"

    local gradle_dir="$TARGET_HOME/gradle"
    local gradle_bin="$gradle_dir/bin/gradle"

    # Get latest version from API
    log_info "Fetching latest Gradle version..."
    local gradle_json
    gradle_json=$(curl -fsSL https://services.gradle.org/versions/current)

    local gradle_version
    gradle_version=$(echo "$gradle_json" | jq -r '.version')

    local gradle_url
    gradle_url=$(echo "$gradle_json" | jq -r '.downloadUrl')

    local gradle_checksum
    gradle_checksum=$(echo "$gradle_json" | jq -r '.checksum')

    log_info "Latest Gradle version: $gradle_version"

    # Check if already installed at correct version
    if [[ -x "$gradle_bin" ]]; then
        local installed_version
        installed_version=$("$gradle_bin" --version 2>/dev/null | grep "^Gradle" | awk '{print $2}' || echo "")
        if [[ "$installed_version" == "$gradle_version" ]]; then
            log_skip "Gradle $gradle_version already installed"
            return
        fi
        log_info "Upgrading Gradle from $installed_version to $gradle_version"
    fi

    # Download, verify and extract before touching the existing installation
    # (/var/tmp because /tmp is held in memory on trixie)
    local work_dir
    work_dir=$(mktemp -d /var/tmp/gradle-install.XXXXXX)

    log_info "Downloading Gradle $gradle_version..."
    if ! curl -fsSL "$gradle_url" -o "$work_dir/gradle.zip" ||
        ! echo "$gradle_checksum  $work_dir/gradle.zip" | sha256sum --check --quiet ||
        ! unzip -q "$work_dir/gradle.zip" -d "$work_dir"; then
        rm -rf "$work_dir"
        log_warning "Gradle download failed or was corrupt. Any existing installation was kept"
        return
    fi

    rm -rf "$gradle_dir"
    mv "$work_dir/gradle-$gradle_version" "$gradle_dir"
    rm -rf "$work_dir"

    # Set ownership
    chown -R "$TARGET_USER:$TARGET_USER" "$gradle_dir"

    log_success "Gradle $gradle_version installed to $gradle_dir"
}

# =============================================================================
# TASK: INSTALL CLAUDE CODE
# =============================================================================

task_install_claude_code() {
    log_task "Installing Claude Code"

    # Installed per user, so it is not on root's PATH
    if [[ -x "$TARGET_HOME/.local/bin/claude" ]]; then
        log_skip "Claude Code already installed"
        return
    fi

    log_info "Downloading and installing Claude Code..."
    curl -fsSL https://claude.ai/install.sh | sudo -u "$TARGET_USER" bash

    log_success "Claude Code installed"
}

# =============================================================================
# TASK: SETUP POSTGRESQL
# =============================================================================

# Print the PostgreSQL version of a container or image (works when stopped)
postgres_version() {
    docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" | sed -n 's/^PG_VERSION=//p'
}

task_setup_postgresql() {
    log_task "Setting up PostgreSQL Docker container"

    # Pull the image
    log_info "Pulling postgres:latest image..."
    docker pull postgres:latest

    if docker container inspect postgres &>/dev/null; then
        log_info "PostgreSQL container already exists"

        # Containers made by older versions of this script had no restart policy
        docker update --restart unless-stopped postgres >/dev/null

        # Pulling a new image does not upgrade a container that already exists
        local running_version latest_version
        running_version=$(postgres_version postgres)
        latest_version=$(postgres_version postgres:latest)
        if [[ "$running_version" != "$latest_version" ]]; then
            log_warning "PostgreSQL container is on $running_version, latest is $latest_version. Back up with pg_dumpall before recreating it"
        else
            log_info "PostgreSQL is up to date ($running_version)"
        fi

        # The published address can't be changed on an existing container
        local bindings
        bindings=$(docker inspect -f '{{json .HostConfig.PortBindings}}' postgres)
        if [[ "$bindings" != *'"HostIp":"127.0.0.1"'* ]]; then
            log_warning "PostgreSQL container accepts connections from the network, and older ones use a password published in this repo. Back up with pg_dumpall, then recreate it"
        fi
    fi

    # The service manager owns how the container is created
    run_as_user "$TARGET_HOME/bin/sm" postgres start

    log_info "Waiting for PostgreSQL to be ready..."
    local ready=false _
    for _ in {1..60}; do
        # Over TCP, because the temporary server used during setup has none
        if docker exec postgres pg_isready -q -h 127.0.0.1 -U postgres; then
            ready=true
            break
        fi
        sleep 1
    done
    if [[ "$ready" != "true" ]]; then
        log_warning "PostgreSQL did not become ready. Check 'docker logs postgres'"
        return
    fi

    log_success "PostgreSQL container running"
}

# =============================================================================
# TASK: VERIFY SERVICE MANAGER
# =============================================================================

task_verify_service_manager() {
    log_task "Verifying Service Manager"

    local sm_script="$TARGET_HOME/bin/sm"

    # Test postgres status
    log_info "Testing 'sm postgres status'..."
    if sudo -u "$TARGET_USER" "$sm_script" postgres status; then
        log_success "PostgreSQL status check works"
    else
        log_warning "PostgreSQL status check returned stopped (may be expected)"
    fi

    # Test gradle status
    log_info "Testing 'sm gradle status'..."
    if sudo -u "$TARGET_USER" "$sm_script" gradle status 2>/dev/null; then
        log_success "Gradle status check works"
    else
        log_info "Gradle daemon not running (expected)"
    fi

    log_success "Service Manager verified"
}

# =============================================================================
# TASK: FINAL CLEANUP
# =============================================================================

task_final_cleanup() {
    log_task "Final cleanup"

    log_info "Running apt autoremove..."
    apt-get "${APT_OPTIONS[@]}" autoremove

    log_info "Running apt clean..."
    apt-get clean

    log_success "Cleanup complete"
}

# =============================================================================
# SUMMARY REPORT
# =============================================================================

show_summary() {
    log_header "CONFIGURATION COMPLETE"

    echo ""
    echo "System Information:"
    echo "  Hostname:     $(hostname)"
    echo "  IP Address:   $(hostname -I | awk '{print $1}')"
    echo "  OS:           $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '"')"
    echo "  Kernel:       $(uname -r)"
    echo "  Architecture: $(uname -m)"
    echo ""
    echo "  Disk Usage:   $(df -h / | awk 'NR==2 {print $3 " / " $2 " (" $5 " used)"}')"
    echo "  Memory:       $(free -h | awk 'NR==2 {print $2 " total, " $7 " available"}')"
    echo ""
    echo "Installed Software:"
    echo "  Docker:       $(docker --version 2>/dev/null | cut -d' ' -f3 | tr -d ',' || echo 'Not found')"
    echo "  Gradle:       $("$TARGET_HOME/gradle/bin/gradle" --version 2>/dev/null | grep "^Gradle" | awk '{print $2}' || echo 'Not found')"
    echo "  Java:         $(java --version 2>/dev/null | head -1 || echo 'Not found')"
    echo "  tmux:         $(tmux -V 2>/dev/null | cut -d' ' -f2 || echo 'Not found')"
    echo "  Claude Code:  $([[ -x "$TARGET_HOME/.local/bin/claude" ]] && echo 'Installed' || echo 'Not found')"
    echo ""
    echo "Configuration:"
    echo "  Locale:       $LOCALE"
    echo "  Timezone:     $TIMEZONE"
    echo "  SSH:          Key-only authentication enabled"
    echo "  Sudo:         Password required"
    echo ""
    echo "Tasks Completed: $TASKS_COMPLETED/$TASKS_TOTAL"
    echo ""

    if [[ ${#WARNINGS[@]} -gt 0 ]]; then
        echo "Warnings:"
        for warning in "${WARNINGS[@]}"; do
            echo "  - $warning"
        done
        echo ""
    fi

    echo "Next Steps:"
    echo "  1. Log out and log back in for group changes to take effect"
    echo "  2. Reboot to apply kernel and interface changes"
    echo "  3. Run 'sm list' to see available services"
    echo ""
    echo "============================================================================="
}

# =============================================================================
# MAIN
# =============================================================================

main() {
    log_header "Raspberry Pi OS Lite Configuration Script"

    parse_arguments "$@"
    preflight_checks

    task_system_update
    task_set_locale
    task_set_timezone
    task_set_hostname
    task_set_wifi_country
    task_disable_interfaces
    task_install_packages
    task_enable_rpi_connect
    task_configure_ssh
    task_configure_sudo
    task_configure_bashrc
    task_configure_tmux
    task_install_gitconfig
    task_install_service_manager
    task_install_docker
    task_install_gradle
    task_install_claude_code
    task_setup_postgresql
    task_verify_service_manager
    task_final_cleanup

    show_summary
}

main "$@"
