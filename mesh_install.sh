#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 24.04 post-install setup
#
# Features:
# - Base tooling
# - iptables-persistent
# - Docker (official repo)
# - Bun
# - uv
# - Google Chrome
# - VS Code
# - TeamViewer
# - Tailscale
# - Optional ROS 2 Jazzy install (default: enabled)
#
# Usage:
#   sudo ./postinstall.sh
#   sudo ./postinstall.sh --no-ros
#   sudo ./postinstall.sh --ros
#   sudo ./postinstall.sh --minimal
#   sudo ./postinstall.sh --full
#
# Notes:
# - Log out and back in after install to use Docker without sudo.
# - Open a new shell after install so Bun / uv / ROS PATH changes apply.

# --- defaults ---
INSTALL_NODE=true
INSTALL_ROS=true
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
    die "Please run this script with sudo: sudo ./postinstall.sh"
  fi
}

apt_install() {
  DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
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

usage() {
  cat <<'EOF'
Usage:
  sudo ./postinstall.sh [options]

Options:
  --ros         Enable ROS installation (default)
  --no-ros      Disable ROS installation
  --minimal     Install a smaller set of packages
  --full        Install the full package set (default)
  -h, --help    Show this help

Examples:
  sudo ./postinstall.sh
  sudo ./postinstall.sh --no-ros
  sudo ./postinstall.sh --minimal --no-ros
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
if [[ ! -d "/home/${USERNAME}" ]]; then
  die "Home directory /home/${USERNAME} not found. Current resolved user: ${USERNAME}"
fi

BASHRC="/home/${USERNAME}/.bashrc"
CODENAME="$(
  . /etc/os-release
  echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}"
)"
ARCH="$(dpkg --print-architecture)"

log "Configuration"
echo "User: ${USERNAME}"
echo "Profile: ${PROFILE}"
echo "ROS installation: ${INSTALL_ROS}"
echo "ROS distro: ${ROS_DISTRO}"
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
  ca-certificates
  gnupg
  lsb-release
  software-properties-common
  apt-transport-https
  iptables-persistent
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
  iptables-persistent
)

# --- system update ---
log "Updating apt metadata"
apt-get update

log "Upgrading installed packages"
apt-get upgrade -y

# --- base packages ---
log "Preconfiguring iptables-persistent for non-interactive install"
echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean true" | debconf-set-selections

if [[ "${PROFILE}" == "minimal" ]]; then
  log "Installing minimal base packages"
  apt_install "${MINIMAL_PACKAGES[@]}"
else
  log "Installing full base packages"
  apt_install "${BASE_PACKAGES[@]}"
fi

# --- node / npm ---
if [[ "${INSTALL_NODE}" == "true" ]]; then
  log "Installing Node.js and npm from Ubuntu repositories"
  apt_install nodejs npm
fi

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

# --- chrome ---
log "Installing Google Chrome"
TMP_CHROME_DEB="/tmp/google-chrome-stable_current_amd64.deb"
wget -O "${TMP_CHROME_DEB}" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
apt-get install -y "${TMP_CHROME_DEB}"
rm -f "${TMP_CHROME_DEB}"

# --- vscode ---
log "Installing Visual Studio Code"
TMP_VSCODE_DEB="/tmp/code_latest_amd64.deb"
wget -O "${TMP_VSCODE_DEB}" "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64"
apt-get install -y "${TMP_VSCODE_DEB}"
rm -f "${TMP_VSCODE_DEB}"

# --- teamviewer ---
log "Installing TeamViewer"
TMP_TEAMVIEWER_DEB="/tmp/teamviewer_amd64.deb"
wget -O "${TMP_TEAMVIEWER_DEB}" https://download.teamviewer.com/download/linux/teamviewer_amd64.deb
apt-get install -y "${TMP_TEAMVIEWER_DEB}"
rm -f "${TMP_TEAMVIEWER_DEB}"

# --- tailscale ---
log "Installing Tailscale"
install -m 0755 -d /usr/share/keyrings
curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${CODENAME}.noarmor.gpg" \
  -o /usr/share/keyrings/tailscale-archive-keyring.gpg
curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${CODENAME}.tailscale-keyring.list" \
  -o /etc/apt/sources.list.d/tailscale.list

apt-get update
apt_install tailscale

systemctl enable tailscaled
systemctl start tailscaled

# --- bun ---
log "Installing Bun"
sudo -u "${USERNAME}" bash -lc 'curl -fsSL https://bun.sh/install | bash'

append_block_if_missing "${BASHRC}" "# Bun" '#
# Bun
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"
'

# --- uv ---
log "Installing uv"
sudo -u "${USERNAME}" bash -lc 'curl -LsSf https://astral.sh/uv/install.sh | sh'

append_block_if_missing "${BASHRC}" "# uv" '#
# uv
export PATH="$HOME/.local/bin:$PATH"
'

# --- ros ---
if [[ "${INSTALL_ROS}" == "true" ]]; then
  log "Installing ROS 2 ${ROS_DISTRO}"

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
  sudo -u "${USERNAME}" bash -lc 'export PATH="$HOME/.local/bin:$PATH"; rosdep update || true'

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
tmux -V || true
code --version || true
google-chrome --version || true
dpkg-query -W -f='iptables-persistent ${Version}\n' iptables-persistent || true
teamviewer --version || dpkg-query -W -f='teamviewer ${Version}\n' teamviewer || true
tailscale version || true
ssh -V || true

sudo -u "${USERNAME}" bash -lc 'export PATH="$HOME/.bun/bin:$HOME/.local/bin:$PATH"; bun --version || true'
sudo -u "${USERNAME}" bash -lc 'export PATH="$HOME/.local/bin:$PATH"; uv --version || true'
node --version || true
npm --version || true

if [[ "${PROFILE}" == "full" ]]; then
  nmap --version | head -n 1 || true
  ethtool --version || true
  lsusb | head -n 5 || true
fi

if [[ "${INSTALL_ROS}" == "true" ]]; then
  sudo -u "${USERNAME}" bash -lc "source /opt/ros/${ROS_DISTRO}/setup.bash && ros2 --help >/dev/null 2>&1 && echo 'ros2 installed successfully' || true"
fi

echo
echo "Done."
echo
echo "Important next steps:"
echo "1. Log out and back in before using Docker without sudo."
echo "2. Open a new terminal so Bun, uv, and ROS are on PATH."
echo "3. If you used --no-ros, ROS was skipped."
