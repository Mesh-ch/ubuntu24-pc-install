#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 24.04 post-install setup
#
# Profiles:
#   full (default)  developer PC: base tooling, Docker, pixi, uv, Bun, Node, Chrome, VS Code,
#                   SSH key for the private Mesh-ch repos
#   minimal         developer PC with a smaller package set
#   field           PC deployed at a customer site: Docker, pixi, Tailscale, TeamViewer Host,
#                   key-only SSH. No GitHub credentials: field PCs run CI-built software and
#                   never build from the private repos.
#
# Usage:
#   sudo ./mesh_install.sh
#   sudo ./mesh_install.sh --minimal
#   sudo ./mesh_install.sh --field
#   sudo ./mesh_install.sh --ros        # also install system ROS 2 Jazzy (off by default)
#
# Notes:
# - The Mesh-ch libraries get ROS 2 from pixi (robostack-jazzy), not from /opt/ros.
#   System ROS is only for tools outside pixi; sourcing it in a shell leaks its paths and
#   its default RMW into pixi environments.
# - Log out and back in after install to use Docker without sudo.
# - Open a new shell after install so PATH changes apply.

# --- defaults ---
INSTALL_ROS=false
PROFILE="full"

ROS_DISTRO="jazzy"
ROS_PACKAGE="ros-jazzy-desktop"
USERNAME="${SUDO_USER:-${USER}}"

# --- helpers ---
log() {
  echo
  echo "==> $1"
}

warn() {
  echo
  echo "WARNING: $1"
}

die() {
  echo
  echo "ERROR: $1" >&2
  exit 1
}

require_sudo() {
  if [[ "${EUID}" -ne 0 ]]; then
    die "Please run this script with sudo: sudo ./mesh_install.sh"
  fi
}

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

as_user() {
  sudo -u "${USERNAME}" bash -lc "$1"
}

append_if_missing() {
  local file="$1"
  local line="$2"

  touch "$file"
  if ! grep -Fqx "$line" "$file"; then
    echo "$line" >> "$file"
  fi
}

append_block_if_missing() {
  local file="$1"
  local marker="$2"
  local block="$3"

  touch "$file"
  if ! grep -Fq "$marker" "$file"; then
    printf "\n%s\n" "$block" >> "$file"
  fi
}

install_deb_from_url() {
  local url="$1"
  local tmp
  tmp="$(mktemp --suffix=.deb)"
  wget -O "${tmp}" "${url}"
  chmod a+r "${tmp}"  # apt's _apt sandbox user must be able to read it
  apt_install "${tmp}"
  rm -f "${tmp}"
}

usage() {
  cat <<'EOF'
Usage:
  sudo ./mesh_install.sh [options]

Options:
  --full        Developer PC, full package set (default)
  --minimal     Developer PC, smaller package set
  --field       Field / customer-site PC (Tailscale, TeamViewer Host, key-only SSH)
  --ros         Also install system ROS 2 Jazzy (default: off; the libraries use pixi)
  --no-ros      Do not install system ROS 2 (default)
  -h, --help    Show this help

Examples:
  sudo ./mesh_install.sh
  sudo ./mesh_install.sh --field
  sudo ./mesh_install.sh --minimal --ros
EOF
}

# --- parse args ---
for arg in "$@"; do
  case "$arg" in
    --no-ros)
      INSTALL_ROS=false
      ;;
    --ros)
      INSTALL_ROS=true
      ;;
    --minimal)
      PROFILE="minimal"
      ;;
    --full)
      PROFILE="full"
      ;;
    --field)
      PROFILE="field"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $arg"
      ;;
  esac
done

require_sudo

# --- validate environment ---
USER_HOME="/home/${USERNAME}"
if [[ ! -d "${USER_HOME}" ]]; then
  die "Home directory ${USER_HOME} not found. Current resolved user: ${USERNAME}"
fi

BASHRC="${USER_HOME}/.bashrc"
CODENAME="$(
  . /etc/os-release
  echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}"
)"
ARCH="$(dpkg --print-architecture)"

log "Configuration"
echo "User: ${USERNAME}"
echo "Profile: ${PROFILE}"
echo "System ROS installation: ${INSTALL_ROS}"
echo "Ubuntu codename: ${CODENAME}"
echo "Architecture: ${ARCH}"

if [[ "${CODENAME}" != "noble" ]]; then
  warn "This script is intended for Ubuntu 24.04 (noble). Detected: ${CODENAME}"
fi

# --- package groups ---
BASE_PACKAGES=(
  vim
  openssh-server
  git
  curl
  htop
  net-tools
  tmux
  build-essential
  nmap
  usbutils
  ethtool
  wget
  unzip
  samba
  rclone  # rebar_reconstruction_core fetches its datasets from Google Drive
  ca-certificates
  gnupg
  lsb-release
  software-properties-common
  apt-transport-https
)

MINIMAL_PACKAGES=(
  vim
  openssh-server
  git
  curl
  htop
  wget
  unzip
  ca-certificates
  gnupg
  software-properties-common
  apt-transport-https
)

FIELD_PACKAGES=(
  "${MINIMAL_PACKAGES[@]}"
  tmux
  net-tools
  usbutils
  ethtool
)

# --- system update ---
log "Updating apt metadata"
apt-get update

log "Upgrading installed packages"
apt-get upgrade -y

# --- base packages ---
case "${PROFILE}" in
  minimal)
    log "Installing minimal base packages"
    apt_install "${MINIMAL_PACKAGES[@]}"
    ;;
  field)
    log "Installing field base packages"
    apt_install "${FIELD_PACKAGES[@]}"
    ;;
  *)
    log "Installing full base packages"
    apt_install "${BASE_PACKAGES[@]}"
    ;;
esac

# --- docker ---
log "Installing Docker from Docker official repository"

install -m 0755 -d /etc/apt/keyrings

if [[ ! -f /etc/apt/keyrings/docker.asc ]]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
fi

cat > /etc/apt/sources.list.d/docker.list <<EOF
deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${CODENAME} stable
EOF

apt-get update
apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

if getent group docker >/dev/null 2>&1; then
  if id -nG "${USERNAME}" | grep -qw docker; then
    echo "User ${USERNAME} is already in docker group"
  else
    log "Adding ${USERNAME} to docker group"
    usermod -aG docker "${USERNAME}"
  fi
fi

systemctl enable docker
systemctl start docker

# --- pixi ---
# Every Mesh-ch library builds and runs in a pixi env; their manifests require pixi >= 0.80.0
# (lock-file v7). The installer fetches the latest release.
log "Installing pixi"
as_user 'curl -fsSL https://pixi.sh/install.sh | PIXI_NO_PATH_UPDATE=1 bash'

append_block_if_missing "${BASHRC}" "# pixi" '#
# pixi
export PATH="$HOME/.pixi/bin:$PATH"
'

if [[ "${PROFILE}" != "field" ]]; then
  # --- node / npm ---
  log "Installing Node.js and npm from Ubuntu repositories"
  apt_install nodejs npm

  # --- chrome ---
  log "Installing Google Chrome"
  install_deb_from_url https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb

  # --- vscode ---
  log "Installing Visual Studio Code"
  install_deb_from_url "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64"

  # --- bun ---
  log "Installing Bun"
  as_user 'curl -fsSL https://bun.sh/install | bash'

  append_block_if_missing "${BASHRC}" "# Bun" '#
# Bun
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
'

  # --- uv ---
  log "Installing uv"
  as_user 'curl -LsSf https://astral.sh/uv/install.sh | sh'

  append_block_if_missing "${BASHRC}" "# uv" '#
# uv
export PATH="$HOME/.local/bin:$PATH"
'

  # --- github ssh key ---
  # The libraries' pixi manifests pull private Mesh-ch repos over ssh://git@github.com.
  # Key has no passphrase so `pixi install` runs unattended; it is this user's personal key,
  # to be added to their own GitHub account (never on a field PC).
  log "Preparing SSH key for GitHub"
  as_user '
    mkdir -p ~/.ssh && chmod 700 ~/.ssh
    [[ -f ~/.ssh/id_ed25519 ]] || ssh-keygen -q -t ed25519 -N "" -C "${USER}@$(hostname)" -f ~/.ssh/id_ed25519
    ssh-keygen -F github.com >/dev/null || ssh-keyscan -t ed25519 github.com >> ~/.ssh/known_hosts 2>/dev/null
  '
fi

if [[ "${PROFILE}" == "field" ]]; then
  # --- tailscale ---
  log "Installing Tailscale"
  curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${CODENAME}.noarmor.gpg" \
    -o /usr/share/keyrings/tailscale-archive-keyring.gpg
  curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${CODENAME}.tailscale-keyring.list" \
    -o /etc/apt/sources.list.d/tailscale.list
  apt-get update
  apt_install tailscale
  systemctl enable --now tailscaled

  # --- teamviewer ---
  # Host edition: unattended access only, the right fit for an unmanned cell PC.
  log "Installing TeamViewer Host"
  install_deb_from_url https://download.teamviewer.com/download/linux/teamviewer-host_amd64.deb

  # TeamViewer cannot reliably control a Wayland session; use Xorg at the login screen.
  if [[ -f /etc/gdm3/custom.conf ]]; then
    if grep -Eq '^#?[[:space:]]*WaylandEnable=' /etc/gdm3/custom.conf; then
      sed -i -E 's/^#?[[:space:]]*WaylandEnable=.*/WaylandEnable=false/' /etc/gdm3/custom.conf
    else
      sed -i 's/^\[daemon\]$/[daemon]\nWaylandEnable=false/' /etc/gdm3/custom.conf
    fi
    echo "Wayland disabled in GDM (takes effect after reboot)"
  else
    warn "/etc/gdm3/custom.conf not found; disable Wayland manually for TeamViewer"
  fi

  # --- ssh hardening ---
  # Only lock out passwords once a key is in place, or this would cut off all SSH access.
  AUTH_KEYS="${USER_HOME}/.ssh/authorized_keys"
  if [[ -s "${AUTH_KEYS}" ]]; then
    log "Hardening SSH: key-only login, no root login"
    # 10- sorts before 50-cloud-init.conf; sshd keeps the first value it reads.
    cat > /etc/ssh/sshd_config.d/10-mesh-field.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
    sshd -t || die "sshd config test failed; check /etc/ssh/sshd_config.d/10-mesh-field.conf"
  else
    warn "${AUTH_KEYS} is empty or missing: SSH password login left ON. Add support keys and re-run with --field."
  fi
fi

# --- ros ---
if [[ "${INSTALL_ROS}" == "true" ]]; then
  log "Installing ROS 2 ${ROS_DISTRO}"
  warn "System ROS is sourced in ~/.bashrc; run pixi tasks from a shell without it, or they may pick up /opt/ros paths."

  add-apt-repository universe -y
  apt-get update

  TMP_ROS_DEB="/tmp/ros2-apt-source.deb"
  wget -O "${TMP_ROS_DEB}" \
    "https://github.com/ros-infrastructure/ros-apt-source/releases/latest/download/ros2-apt-source_${CODENAME}_all.deb"

  apt-get install -y "${TMP_ROS_DEB}"
  rm -f "${TMP_ROS_DEB}"

  apt-get update
  apt_install "${ROS_PACKAGE}" python3-colcon-common-extensions python3-rosdep

  if [[ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]]; then
    log "Initializing rosdep"
    rosdep init || true
  fi

  log "Updating rosdep for ${USERNAME}"
  as_user 'export PATH="$HOME/.local/bin:$PATH"; rosdep update || true'

  append_if_missing "${BASHRC}" "source /opt/ros/${ROS_DISTRO}/setup.bash"
fi

# --- ssh ---
log "Enabling SSH server"
systemctl enable ssh
systemctl restart ssh

# --- checks ---
log "Checking installed tools"

docker --version || true
git --version || true
curl --version | head -n 1 || true
vim --version | head -n 1 || true
htop --version || true
ssh -V || true
as_user 'export PATH="$HOME/.pixi/bin:$PATH"; pixi --version || true'

if [[ "${PROFILE}" != "field" ]]; then
  code --version || true
  google-chrome --version || true
  as_user 'export PATH="$HOME/.bun/bin:$PATH"; bun --version || true'
  as_user 'export PATH="$HOME/.local/bin:$PATH"; uv --version || true'
  node --version || true
  npm --version || true
fi

if [[ "${PROFILE}" == "full" ]]; then
  tmux -V || true
  nmap --version | head -n 1 || true
  ethtool --version || true
  rclone version | head -n 1 || true
  lsusb | head -n 5 || true
fi

if [[ "${PROFILE}" == "field" ]]; then
  tailscale version | head -n 1 || true
  teamviewer --version 2>/dev/null | head -n 1 || true
fi

if [[ "${INSTALL_ROS}" == "true" ]]; then
  as_user "source /opt/ros/${ROS_DISTRO}/setup.bash && ros2 --help >/dev/null 2>&1 && echo 'ros2 installed successfully' || true"
fi

echo
echo "Done."
echo
echo "Important next steps:"
echo "1. Log out and back in before using Docker without sudo."
echo "2. Open a new terminal so pixi (and Bun, uv, ROS) are on PATH."
if [[ "${PROFILE}" == "field" ]]; then
  echo "3. Join the tailnet:            sudo tailscale up"
  echo "4. Assign TeamViewer to the Mesh account (token from the TeamViewer Management Console):"
  echo "                                sudo teamviewer assignment --token <TOKEN>"
  echo "5. Reboot so the login screen uses Xorg (needed by TeamViewer)."
else
  echo "3. Add this SSH key to your GitHub account (https://github.com/settings/keys),"
  echo "   then authorize it for the Mesh-ch organization's SSO if prompted:"
  echo
  cat "${USER_HOME}/.ssh/id_ed25519.pub"
  echo
  echo "   Check with: ssh -T git@github.com"
fi
