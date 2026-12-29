#!/usr/bin/env bash
# every package the menu offers must be installable, under its name on this distribution
set -euo pipefail
cd "$(dirname "$0")/.."
die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
eval "$(sed -n '/^# --- distro ---/,/^# --- end distro ---/p' multi-distro-server-init.sh)"
if [ "$ID" = debian ]; then sed -i 's/^Components: main.*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources; fi
pkg_refresh
extra_repos
[ $FAMILY != rhel ] || pkg_refresh
list=$(sed -n '/^  for p in bash-completion/,/; do$/p' multi-distro-server-init.sh | tr -d '\\' | sed 's/^ *for p in//; s/; do$//')
missing=0 n=0
# plus everything the other tasks install
extra="sudo whiptail openssh-client openssh-server ufw fail2ban python3-systemd tzdata locales xauth iptables vim tmux bash-completion ca-certificates curl"
case $FAMILY in
  debian) extra+=" systemd-timesyncd unattended-upgrades" ;;
  rhel) extra+=" chrony policycoreutils-python-utils dnf-automatic" ;;
  fedora) extra+=" chrony policycoreutils-python-utils dnf5-plugin-automatic" ;;
  suse) extra+=" chrony policycoreutils-python-utils docker docker-buildx" ;;
  arch) extra+=" docker docker-buildx" ;;
esac
for p in $list $extra; do
  name=$(pkg_name "$p"); [ -n "$name" ] || continue
  n=$((n + 1))
  pkg_available "$name" || { echo "not available: $name (menu name: $p)"; missing=1; }
done
echo "$n packages checked on $PRETTY_NAME"
[ "$n" -gt 50 ] && [ $missing = 0 ]
