# Raspberry Pi OS Lite Setup

A configuration script that takes a fresh Raspberry Pi OS Lite (64-bit) installation to a fully configured development server.

## Prerequisites

- Raspberry Pi with 64-bit OS Lite installed
- SSH access enabled
- Internet connectivity
- At least 2GB free disk space

## Usage

### Basic

```bash
curl -fsSL https://raw.githubusercontent.com/0x4d616e6e79/setup/master/setup.sh | sudo bash
```

### With Custom Hostname

```bash
curl -fsSL https://raw.githubusercontent.com/0x4d616e6e79/setup/master/setup.sh | sudo bash -s -- --hostname mypi
```

## What Gets Configured

| Category | Configuration |
|----------|---------------|
| **System** | Locale (en_US.UTF-8), Timezone (America/Chicago) |
| **Packages** | build-essential, cmake, make, gh, jq, vim, git, tree, curl, wget, unzip, openjdk-21-jdk-headless, powerline, powerline-gitstatus, tmux |
| **SSH** | Key-only authentication, root login disabled, empty passwords disabled |
| **Security** | Sudo requires password (skipped if your account has none) |
| **Interfaces** | SSH enabled; SPI, I2C, Serial, 1-Wire disabled |
| **Raspberry Pi Connect** | Connect Lite enabled for the user running the script, kept running when logged out, and turned off for other accounts |
| **Docker** | Installed and configured, user added to docker group |
| **Gradle** | Latest version installed to ~/gradle |
| **Claude Code** | Installed via official installer |
| **tmux** | Shift+Enter and desktop notifications set up for Claude Code in ~/.tmux.conf (existing settings kept) |
| **PostgreSQL** | Latest version in a Docker container, starts on boot, reachable from the Pi only |
| **Shell** | Powerline prompt, PATH configured for ~/bin and ~/gradle/bin |

## Post-Installation

After the script completes:

1. **Log out and back in** for group changes to take effect
2. **Reboot** to apply kernel and interface changes
3. If the script warned that Raspberry Pi Connect is not signed in, run `rpi-connect signin` (without sudo). Devices set up for Connect in Raspberry Pi Imager sign themselves in
4. Run `sm list` to see available services

## Service Manager

The script installs a service manager (`sm`) for controlling services:

```bash
sm postgres start    # Start PostgreSQL container
sm postgres stop     # Stop PostgreSQL container
sm postgres status   # Check if running
sm postgres info     # Show connection details
sm postgres query "SELECT version();"   # Run a SQL query
sm gradle status     # Check Gradle daemon status
sm check             # Update packages, check Raspberry Pi Connect
sm list              # List all services
sm help              # Show help
```

### PostgreSQL

The password is generated on first use and shown by `sm postgres info`. Data is kept in the `postgres-data` Docker volume.

PostgreSQL only accepts connections from the Pi itself. To use it from another computer, open an SSH tunnel and connect to `localhost:5432`:

```bash
ssh -L 5432:localhost:5432 user@mypi
```

Re-running the script does not upgrade or replace an existing container. It prints a warning if yours is out of date or open to the network. Export your data with `pg_dumpall` before recreating it.

## Notes

- Script is idempotent - safe to run multiple times
- Designed for headless operation (no GUI dependencies)
- Wired Ethernet assumed (WiFi country set to US to avoid warnings)
