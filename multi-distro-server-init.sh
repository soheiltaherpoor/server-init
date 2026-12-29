#!/usr/bin/env bash
# Interactive first-time setup for Linux servers with systemd (Debian, Ubuntu, RHEL family, Fedora, openSUSE, Arch). Run as root: bash multi-distro-server-init.sh
# Created by: Soheil TaherPoor
# Optional, next to this script: ssh-extra.tar.gz (CA key, principals, revoked keys, authorized_keys).
# Asks every question first, then applies. Changed files are backed up as <file>.bak-<time>.
set -euo pipefail
export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"   # plain "su" can leave out sbin

TS=$(date +%Y%m%d_%H%M%S)
DIR=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
export DEBIAN_FRONTEND=noninteractive
SIGN="Created by: Soheil TaherPoor"

die()  { echo "ERROR: $*" >&2; exit 1; }
WARNINGS=()
warn() { echo "WARNING: $*" >&2; WARNINGS+=("$*"); }
step() { printf '\n=== %s ===  (%s)\n' "$*" "$SIGN"; }
bak()  { if [ -e "$1" ] && [ ! -e "$1.bak-$TS" ]; then cp -a "$1" "$1.bak-$TS"; fi; }  # keep the first copy
has()  { [[ " ${SEL:-} " == *" $1 "* ]]; }
opt()  { [[ " $1 " == *" $2 "* ]]; }

[ "$(id -u)" -eq 0 ] || die "run as root (without sudo: 'su -', then run it again)"

# --- distro --- (tests/check-packages-multi.sh loads this block)
. /etc/os-release
case "$ID" in
  debian|ubuntu) FAMILY=debian ;;
  rocky|almalinux|centos|rhel) FAMILY=rhel ;;
  fedora) FAMILY=fedora ;;
  opensuse-leap|opensuse-tumbleweed) FAMILY=suse ;;
  arch) FAMILY=arch ;;
  *) die "unsupported distribution: $ID" ;;
esac
SVC=sshd; ADMGRP=wheel
# the menus use Debian package names; "name=" means there is no equivalent here
EL="whiptail=newt openssh-client=openssh-clients iputils-ping=iputils mtr-tiny=mtr bind9-dnsutils=bind-utils fdisk=util-linux \
  gnupg=gnupg2 intel-microcode=microcode_ctl netcat-openbsd=nmap-ncat netcat-traditional= apt-listchanges= apt-transport-https= \
  reportbug= manpages=man-pages cloud-utils=cloud-utils-growpart vim=vim-enhanced xauth=xorg-x11-xauth locales=glibc-langpack-en \
  iptables=iptables-nft fail2ban=fail2ban-server"
case $FAMILY in
  debian) SVC=ssh; ADMGRP=sudo; MAP="" ;;
  rhel)   MAP="$EL genisoimage=xorriso lsb-release="
    case ${VERSION_ID%%.*} in 9) MAP+=" plocate=mlocate" ;; 10) MAP+=" iotop=iotop-c" ;; esac ;;
  fedora) MAP="$EL lsb-release=lsb_release wget=wget2-wget iotop=iotop-c" ;;
  suse)   MAP="whiptail=newt openssh-client=openssh openssh-server=openssh iputils-ping=iputils mtr-tiny=mtr bind9-dnsutils=bind-utils \
    fdisk=util-linux cloud-utils=growpart gnupg=gpg2 intel-microcode=ucode-intel genisoimage=mkisofs manpages=man-pages man-db=man iperf3=iperf \
    netcat-traditional= apt-listchanges= apt-transport-https= reportbug= locales=glibc-locale tzdata=timezone" ;;
  arch)   MAP="whiptail=libnewt openssh-client=openssh openssh-server=openssh iputils-ping=iputils mtr-tiny=mtr netcat-openbsd=openbsd-netcat \
    netcat-traditional= rsyslog= zerofree= bind9-dnsutils=bind telnet=inetutils fdisk=util-linux cloud-utils=cloud-guest-utils \
    intel-microcode=intel-ucode genisoimage=cdrtools manpages=man-pages gdisk=gptfdisk yq=go-yq xauth=xorg-xauth \
    apt-listchanges= apt-transport-https= reportbug= locales= python3-systemd=python-systemd" ;;
esac
pkg_name() { # Debian name -> name on this distribution (empty = none)
  local kv
  for kv in $MAP; do if [ "${kv%%=*}" = "$1" ]; then echo "${kv#*=}"; return; fi; done
  echo "$1"
}
pkg_refresh() {
  case $FAMILY in
    debian) apt-get update ;;
    rhel|fedora) dnf -y makecache ;;
    suse) zypper -n refresh ;;
    arch) # Arch supports only full upgrades, never "-Sy" followed by an install
      pacman -Syu --noconfirm
      if ls -d /usr/lib/modules/*/ >/dev/null 2>&1 && [ ! -d "/usr/lib/modules/$(uname -r)" ]; then
        die "the kernel was upgraded: reboot, then run the script again"
      fi ;;
  esac
}
pkg_install() {
  local p n l=()
  for p in "$@"; do
    n=$(pkg_name "$p"); [ -n "$n" ] || continue
    # minimal RHEL images ship curl-minimal, which conflicts with curl
    if [ $FAMILY = rhel ] && [ "$n" = curl ] && command -v curl >/dev/null; then continue; fi
    l+=("$n")
  done
  [ ${#l[@]} -gt 0 ] || return 0
  case $FAMILY in
    debian) apt-get install -y "${l[@]}" ;;
    rhel|fedora) dnf install -y "${l[@]}" ;;
    suse) zypper -n install "${l[@]}" ;;
    arch) pacman -S --needed --noconfirm "${l[@]}" ;;
  esac
}
pkg_available() { # name on this distribution
  case $FAMILY in
    debian) [[ $(apt-cache policy "$1") =~ Candidate:\ [^\(] ]] ;;
    rhel|fedora) dnf -q list "$1" >/dev/null 2>&1 ;;
    suse) zypper -n -q search --match-exact --provides "$1" >/dev/null 2>&1 ;;   # also virtual names
    arch) pacman -Si "$1" >/dev/null 2>&1 ;;
  esac
}
pkg_upgrade() {
  case $FAMILY in
    debian) apt-get upgrade -y ;;
    rhel|fedora) dnf upgrade -y ;;
    suse) if [ "$ID" = opensuse-tumbleweed ]; then zypper -n dup; else zypper -n update; fi ;;
    arch) pacman -Syu --noconfirm ;;
  esac
}
extra_repos() { # RHEL family: ufw, fail2ban, htop and others live in EPEL (some need CRB)
  [ $FAMILY = rhel ] || return 0
  if ! rpm -q epel-release >/dev/null 2>&1; then
    echo "Enabling the EPEL repository"
    if [ "$ID" = rhel ]; then dnf install -y "https://dl.fedoraproject.org/pub/epel/epel-release-latest-${VERSION_ID%%.*}.noarch.rpm"
    else dnf install -y epel-release; fi || { warn "EPEL could not be enabled: some packages will be missing"; return 0; }
  fi
  if command -v crb >/dev/null; then crb enable >/dev/null || warn "CRB repository not enabled"; fi
}
# --- end distro ---
selinux_on() { command -v getenforce >/dev/null && [ "$(getenforce)" != Disabled ]; }
nm_active()  { command -v nmcli >/dev/null && systemctl is-active --quiet NetworkManager; }
APT=/etc/apt
BACKUPS=/var/backups/server-init
# a leftover installation DVD makes "apt-get update" fail
disable_cdrom() {
  local f
  for f in $APT/sources.list $APT/sources.list.d/*.list; do
    if [ -f "$f" ] && grep -qE '^[[:space:]]*deb(-src)?[[:space:]].*cdrom:' "$f"; then
      mkdir -p $BACKUPS; cp -a "$f" "$BACKUPS/${f##*/}.$TS"
      sed -i -E '/^[[:space:]]*deb(-src)?[[:space:]].*cdrom:/s/^/# /' "$f"
      echo "Disabled CD-ROM source in $f"
    fi
  done
  for f in $APT/sources.list.d/*.sources; do
    if [ -f "$f" ] && grep -qE '^URIs:.*cdrom:' "$f"; then mv "$f" "$f.disabled"; echo "Disabled $f"; fi
  done
}
# official repositories of this distribution
ARCH=""; [ $FAMILY != debian ] || ARCH=$(dpkg --print-architecture)
if [ "$ID" = debian ]; then
  MAIN=http://deb.debian.org/debian; SEC=http://security.debian.org/debian-security; COMP="main contrib non-free non-free-firmware"
else
  MAIN=http://archive.ubuntu.com/ubuntu; SEC=http://security.ubuntu.com/ubuntu; COMP="main restricted universe multiverse"
  case $ARCH in amd64|i386) ;; *) MAIN=http://ports.ubuntu.com/ubuntu-ports; SEC=$MAIN ;; esac
fi
snapshot_apt() { # sets SNAP
  SNAP=$(mkdir -p $BACKUPS && mktemp -d "$BACKUPS/repos-$(date +%Y%m%d_%H%M%S_%N)-XXXX")
  mkdir -p "$SNAP/sources.list.d"
  if [ -f $APT/sources.list ]; then cp -a $APT/sources.list "$SNAP/"; fi
  cp -a $APT/sources.list.d/. "$SNAP/sources.list.d/"
}
restore_apt() { # snapshot-dir
  rm -rf $APT/sources.list $APT/sources.list.d
  mkdir -p $APT/sources.list.d
  if [ -f "$1/sources.list" ]; then cp -a "$1/sources.list" $APT/; fi
  cp -a "$1/sources.list.d/." $APT/sources.list.d/
}
apt_check() { apt-get update -o APT::Update::Error-Mode=any; }
keep_or_revert() {
  if apt_check; then return 0; fi
  restore_apt "$SNAP"; rm -rf "$SNAP"
  warn "$1 failed 'apt-get update' and was reverted (an already broken third-party repository also causes this)"
  return 1
}
apt_unchanged() { # nothing differs from $SNAP: drop it, so "undo" goes to a real change
  diff -r "$SNAP/sources.list.d" $APT/sources.list.d >/dev/null 2>&1 &&
    { [ ! -f "$SNAP/sources.list" ] || cmp -s "$SNAP/sources.list" $APT/sources.list; }
}
deb822() { # url suites components keyring
  printf 'Types: deb\nURIs: %s\nSuites: %s\nComponents: %s\nSigned-By: %s\n\n' "$@"
}
write_distro() {
  local ring f out=$APT/sources.list.d/$ID.sources suites="$VERSION_CODENAME $VERSION_CODENAME-updates"
  for ring in /usr/share/keyrings/$ID-archive-keyring.{pgp,gpg}; do [ -f "$ring" ] && break; done
  if [ "$ID" = ubuntu ]; then suites="$suites $VERSION_CODENAME-backports"; fi
  # drop the old definitions of the distribution so nothing is listed twice
  local re="^[[:space:]]*deb(-src)?[[:space:]]+(\[[^]]*\][[:space:]]+)?[^[:space:]]+[[:space:]]+$VERSION_CODENAME(-(updates|security|backports|proposed))?[[:space:]]+([^#]*[[:space:]])?main([[:space:]]|$)"
  for f in $APT/sources.list $APT/sources.list.d/$ID.list; do
    if [ -f "$f" ]; then sed -i -E "/$(sed 's#/#\\/#g' <<< "$re")/s/^/# replaced by server-init: /" "$f"; fi
  done
  {
    deb822 "$MAIN" "$suites" "$COMP" "$ring"
    if [ -n "$SEC" ]; then deb822 "$SEC" "$VERSION_CODENAME-security" "$COMP" "$ring"; fi
  } > "$out"
}

# configured (not downloaded) sources: is the main archive of this release among them?
has_main_repo() {
  apt-get indextargets --no-release-info --format '$(RELEASE)|$(COMPONENT)' 'Created-By: Packages' |
    grep -xE "($VERSION_CODENAME|stable)\|main" >/dev/null
}
# a DVD/USB install without a network mirror leaves no usable main repository
ensure_main_repo() {
  if [ $FAMILY != debian ] || [ "${0##*/}" = change-ip ] || [ -z "${VERSION_CODENAME:-}" ] || has_main_repo; then return 0; fi
  step "Missing main repository"
  warn "no $ID main repository was configured: adding $MAIN"
  snapshot_apt; write_distro
  keep_or_revert "Adding the main repository" ||
    die "cannot use $MAIN. Point /etc/apt/sources.list at a mirror this server can reach, then run again"
}

boot=()   # needed already while asking questions
command -v sudo >/dev/null || boot+=(sudo)   # always, whatever is ticked later
command -v whiptail >/dev/null || boot+=(whiptail)
command -v ssh-keygen >/dev/null || boot+=(openssh-client)
if [ ${#boot[@]} -gt 0 ]; then
  if [ $FAMILY = debian ]; then disable_cdrom; ensure_main_repo; fi
  pkg_refresh; pkg_install "${boot[@]}"
fi

# ---------- dialogs ----------
ui()     { whiptail --backtitle "$SIGN" --title "server-init ($PRETTY_NAME)" "$@" 3>&1 1>&2 2>&3; }
check()  { local t=$1; shift; ui --separate-output --checklist "$t  (Space = toggle)" 22 78 14 "$@" | tr '\n' ' '; }
radio()  { local t=$1; shift; ui --radiolist "$t" 16 78 6 "$@"; }
ask()    { ui --inputbox "$1" 11 78 -- "${2:-}"; }
yesno()  { ui --yesno "$1" 14 78; }

# ---------- validation ----------
valid_ip() {
  [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local o; for o in ${1//./ }; do ((10#$o <= 255)) || return 1; done
}
valid_cidr() { [[ $1 == */* ]] && valid_ip "${1%/*}" && [[ ${1#*/} =~ ^([0-9]|[12][0-9]|3[0-2])$ ]]; }
ask_valid() { # prompt default test-function [allow-empty]
  local v=$2
  while :; do
    v=$(ask "$1" "$v") || return 1
    if { [ -n "${4:-}" ] && [ -z "$v" ]; } || "$3" "$v"; then echo "$v"; return; fi
    ui --msgbox "Invalid value: $v" 8 60 >/dev/null || true
  done
}
valid_host() { [[ $1 =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; }
valid_user() { [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }
valid_port() { [[ $1 =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535)); }
valid_targets() { local t; [ -n "$1" ] || return 1; for t in $1; do [[ $t =~ ^[A-Za-z0-9.-]+:[0-9]{1,5}$ ]] || return 1; done; }
valid_ips()  { local i; [ -n "$1" ] || return 1; for i in $1; do valid_ip "$i" || return 1; done; }

SSHD=/usr/sbin/sshd
ssh_port_now() {
  local p
  [ -x $SSHD ] || { echo "22 "; return; }
  mkdir -p /run/sshd   # sshd -T fails without it (socket activation)
  ssh-keygen -A >/dev/null   # and without host keys; this only creates missing ones
  p=$($SSHD -T -C user=root,host=localhost,addr=127.0.0.1 2>/dev/null | awk '$1=="port"{print $2}' | tr '\n' ' ') || return 1
  echo "${p:-22 }"
}

# =====================================================================
# 1. QUESTIONS
# =====================================================================
if [ "${0##*/}" = change-ip ]; then
  SEL="network dns"
else
  MENU=( \
    repos    "Package repositories (mirror, third-party)"    OFF \
    upgrade  "Upgrade all installed packages"                ON \
    packages "Install packages (choose next)"                ON \
    hostname "Hostname and /etc/hosts"                       ON \
    network  "Static IP, gateway, extra route"               OFF \
    dns      "DNS servers"                                   OFF \
    time     "Timezone, locale and NTP"                      ON \
    shell    "Aliases, prompt, history"                      ON \
    editors  "vim and tmux settings"                         ON \
    motd     "Login banner"                                  ON \
    user     "Admin user (sudo, SSH key)"                    OFF \
    ssh      "SSH server settings"                           ON \
    ufw      "Firewall (UFW)"                                ON \
    nat      "NAT for Docker ranges, persistent"             ON \
    docker   "Docker + Compose from GitHub"                  OFF \
    fail2ban "fail2ban for SSH"                              ON \
    sysctl   "Kernel and network tuning"                     ON \
    journal  "Limit journal size to 500M"                    ON \
    updates  "Automatic security updates: choose on/off"     ON \
    grub     "mitigations=off (less CPU protection)"         OFF \
    identity "Cloned VM: new SSH host keys and machine-id"   OFF)
  hide=""
  [ $FAMILY = debian ] || hide="repos"
  case $FAMILY in suse|arch) hide+=" grub updates" ;; esac
  [ $FAMILY = debian ] || nm_active || hide+=" network"
  shown=()
  for ((i = 0; i < ${#MENU[@]}; i += 3)); do opt "$hide" "${MENU[i]}" || shown+=("${MENU[@]:i:3}"); done
  SEL=$(check "What should be set up?" "${shown[@]}")
fi
[ -n "${SEL// /}" ] || die "nothing selected"
NEWHOST=$(uname -n)

if has packages; then
  P=()
  for p in bash-completion ca-certificates curl wget git vim nano less man-db tmux screen tree jq yq \
           zip unzip zstd rsync rclone openssl certbot htop btop atop iotop iftop nload ncdu lsof strace \
           ltrace sysstat net-tools iputils-ping ethtool traceroute mtr-tiny tcpdump nmap netcat-openbsd \
           telnet iperf3 whois bind9-dnsutils fdisk parted fio cloud-utils open-vm-tools rsyslog gnupg \
           pciutils usbutils dmidecode gdisk zerofree intel-microcode plocate skopeo genisoimage \
           lsb-release netcat-traditional apt-listchanges apt-transport-https reportbug os-prober manpages pcp; do
    s=ON; case $p in screen|certbot|fio|cloud-utils|open-vm-tools|ltrace|atop|nload|yq|\
                    pciutils|usbutils|dmidecode|gdisk|zerofree|intel-microcode|plocate|skopeo|genisoimage|lsb-release|netcat-traditional|apt-listchanges|apt-transport-https|reportbug|os-prober|manpages|pcp) s=OFF ;; esac
    P+=("$p" "" "$s")
  done
  PKGS=$(check "Packages (newest version in the enabled repositories)" "${P[@]}")
fi

if has hostname; then NEWHOST=$(ask_valid "Hostname" "$NEWHOST" valid_host); fi

if has network; then
  IFACE=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}') || true
  IFACE=$(ask "Interface" "${IFACE:-eth0}")
  [[ $IFACE =~ ^[a-zA-Z0-9._-]+$ ]] || die "bad interface name"
  CUR=$(ip -4 -o addr show "$IFACE" 2>/dev/null | awk '{print $4; exit}') || true
  GW=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}') || true
  ADDR=$(ask_valid "IP address with prefix, e.g. 192.0.2.10/24" "$CUR" valid_cidr)
  GW=$(ask_valid "Default gateway (empty = none)" "$GW" valid_ip empty)
  NDNS=$(ask_valid "DNS servers (space separated)" "8.8.8.8 1.1.1.1" valid_ips)
  RNET=$(ask_valid "Extra route network, e.g. 198.51.100.0/24 (empty = none)" "" valid_cidr empty)
  if [ -n "$RNET" ]; then RVIA=$(ask_valid "Gateway for $RNET" "" valid_ip); fi
  if [ $FAMILY = debian ]; then what="REPLACES the network configuration with a single interface ($IFACE). Other interfaces configured today would be dropped."
  else what="sets a static address on the NetworkManager connection of $IFACE."; fi
  yesno "This $what It takes effect after reboot. Continue?" || die "cancelled"
fi
if has dns; then
  if has network; then DNS=$NDNS; else DNS=$(ask_valid "DNS servers (space separated)" "8.8.8.8 1.1.1.1" valid_ips); fi
fi

if has time; then
  TZN=$(timedatectl show -p Timezone --value 2>/dev/null) || TZN=""
  TZN=$(ask "Timezone" "${TZN:-Etc/UTC}"); [ -f "/usr/share/zoneinfo/$TZN" ] || die "unknown timezone: $TZN"
  NTP=$(ask "NTP server (empty = keep distribution default)" "pool.ntp.org")
  [[ $NTP =~ ^[a-zA-Z0-9.:\ -]*$ ]] || die "bad NTP server"
fi

if has shell; then
  ALIASES=$(check "Aliases and shell options" \
    ll "ll = ls -alh --color" ON  color "colored ls, grep, ip, diff" ON  human "df -h, free -h" ON \
    ports "ports = ss -tulpn" ON  safe "rm/cp/mv ask first" OFF  prompt "colored prompt" ON \
    history "timestamped, unlimited history" ON)
  MORE=$(ask "Extra aliases as name=command, separated by ;  (empty = none)" "")
fi

# quoted heredoc: the art is full of backslashes and backticks
default_banner() {
  cat <<'EOF'
__        __   _
\ \      / /__| | ___ ___  _ __ ___   ___
 \ \ /\ / / _ \ |/ __/ _ \| '_ ` _ \ / _ \
  \ V  V /  __/ | (_| (_) | | | | | |  __/
   \_/\_/ \___|_|\___\___/|_| |_| |_|\___|

                Welcome To VPS Machine
            Powered By Soheil TaherPoor ☑️
EOF
}
MOTD=""; MOTDOPT=""
if has motd; then
  MODE=$(radio "Login banner" default "built-in Welcome design" ON  line "one line of my own" OFF \
    multi "multi-line (motd.txt next to the script, else editor)" OFF)
  case $MODE in
    line) MOTD=$(ask "Banner text (empty = built-in design)" "") ;;
    multi)
      if [ -f "$DIR/motd.txt" ]; then MOTD=$(cat "$DIR/motd.txt")
      else
        t=$(mktemp); ed=$(command -v nano || command -v vim || command -v vi) || die "no editor; put motd.txt next to the script"
        "$ed" "$t" </dev/tty >/dev/tty; MOTD=$(cat "$t"); rm -f "$t"
      fi ;;
  esac
  MOTDOPT=$(check "Banner options" info "show system info (IP, load, memory, disk) at login" ON \
    prelogin "also show the banner before SSH login" OFF)
fi

if has repos; then
  [ -n "${VERSION_CODENAME:-}" ] || die "no release codename in /etc/os-release"
  RMODE=$(radio "Distribution repositories" keep "leave as they are" ON  official "official servers" OFF \
    mirror "my own mirror" OFF  restore "undo the last repository change" OFF)
  url_re='^https?://[A-Za-z0-9._~:/+-]+$'
  if [ "$RMODE" = mirror ]; then
    MAIN=$(ask "Mirror URL for $ID (the folder that contains dists/)" "$MAIN"); [[ $MAIN =~ $url_re ]] || die "bad URL: $MAIN"
    SEC=$(ask "Security mirror URL (many mirrors do not carry it; empty = no security updates)" "$SEC")
    [ -z "$SEC" ] || [[ $SEC =~ $url_re ]] || die "bad URL: $SEC"
  fi
  if [ "$RMODE" = official ] || [ "$RMODE" = mirror ]; then
    COMP=$(ask "Components" "$COMP"); [[ $COMP =~ ^[a-z\ -]+$ ]] || die "bad components"
  fi
  TP=(); TPALL=""; TPON=""; ADDNAME=""
  if [ "$RMODE" != restore ]; then
    for f in $APT/sources.list.d/*; do
      [ -f "$f" ] || continue; n=${f##*/}
      case $n in
        debian.sources*|ubuntu.sources*) continue ;;
        *.list|*.sources) TP+=("$n" "" ON) ;;
        *.list.disabled|*.sources.disabled) n=${n%.disabled}; TP+=("$n" "" OFF) ;;
        *) continue ;;
      esac
      TPALL+="$n "
    done
    if [ ${#TP[@]} -gt 0 ]; then TPON=$(check "Third-party repository files (ticked = enabled)" "${TP[@]}"); fi
    ADDNAME=$(ask "Add a repository: short name (empty = none)" "")
    if [ -n "$ADDNAME" ]; then
      [[ $ADDNAME =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ "$ADDNAME" != debian ] && [ "$ADDNAME" != ubuntu ] || die "bad name"
      AURL=$(ask "Repository URL" ""); [[ $AURL =~ $url_re ]] || die "bad URL"
      ASUITE=$(ask "Suite (end with / for a flat repository)" "$VERSION_CODENAME"); [[ $ASUITE =~ ^[A-Za-z0-9._/-]+$ ]] || die "bad suite"
      ACOMP=$(ask "Components" "main"); [[ $ACOMP =~ ^[A-Za-z0-9.\ _-]*$ ]] || die "bad components"
      AKEY=$(ask "Signing key URL" ""); [[ $AKEY =~ $url_re ]] || die "a signing key URL is required"
    fi
  fi
fi

ADMIN=""
if has user; then
  ADMIN=$(ask_valid "Admin user name" "newuser" valid_user)
  UOPT=$(check "Options for $ADMIN" sudo "member of $ADMGRP (sudo)" ON  nopass "sudo without password" ON  passwd "set a password now" OFF)
  PUBKEY=$(ask "Public SSH key for $ADMIN (empty = use ssh-extra only)" "")
  [ -z "$PUBKEY" ] || ssh-keygen -lf - <<< "$PUBKEY" >/dev/null 2>&1 || die "that is not a complete public SSH key"
fi

if has ssh; then
  CURPORT=$(ssh_port_now) || die "cannot read the SSH port: check 'sshd -T' first"
  PORT=$(ask_valid "SSH port" "${CURPORT%% *}" valid_port)
  ROOTLOGIN=$(radio "Root login over SSH" prohibit-password "key only" ON  no "not allowed" OFF  yes "password allowed" OFF)
  PWAUTH=$(radio "Password authentication" no "keys only" ON  yes "allowed" OFF)
  SSHF=$(check "SSH forwarding" x11 "X11 forwarding (installs xauth)" ON  agent "SSH agent forwarding" ON)
  RUSER=$(ask_valid "Jailed SSH user: no shell, key only (empty = none)" "mrnobody" valid_user empty)
  if [ -n "$RUSER" ]; then
    if [ "$RUSER" = "${ADMIN:-}" ] || [ "$RUSER" = "${SUDO_USER:-}" ]; then die "the jailed user cannot be your admin account"; fi
    if id "$RUSER" >/dev/null 2>&1; then
      uid=$(id -u "$RUSER")
      { [ "$uid" -ge 1000 ] && [ "$uid" -ne 65534 ]; } || die "$RUSER is a system account"
      if [[ " $(id -nG "$RUSER") " =~ \ (sudo|docker|wheel|adm|lxd|disk)\  ]]; then die "$RUSER is in a privileged group; remove it first"; fi
      yesno "$RUSER already exists. It will lose its shell and password login. Continue?" || die "cancelled"
    fi
    JMODE=$(radio "What may $RUSER do?" sftp "file transfer only, locked in /srv/jail" ON  tunnel "port forwarding only, to listed targets" OFF)
    if [ "$JMODE" = tunnel ]; then TARGETS=$(ask_valid "Allowed tunnel targets, host:port (space separated)" "" valid_targets); fi
    JKEY=$(ask "Public SSH key for $RUSER (empty = ssh-extra or certificate only)" "")
    [ -z "$JKEY" ] || ssh-keygen -lf - <<< "$JKEY" >/dev/null 2>&1 || die "that is not a public SSH key"
  fi
fi

if has ufw; then
  PORTS=$(ask "Extra ports to allow, e.g. 80/tcp 443/tcp (SSH is always allowed)" "")
  for p in $PORTS; do [[ $p =~ ^[0-9]{1,5}(:[0-9]{1,5})?/(tcp|udp)$ ]] || die "bad port: $p (use 80/tcp)"; done
fi

RANGES="172.16.0.0/12 192.168.0.0/16"   # Docker and private ranges, forwarded and NATed
if has nat; then
  RANGES=$(ask "Source ranges to NAT (space separated)" "$RANGES")
  [ -n "$RANGES" ] || die "no NAT range"
  for r in $RANGES; do valid_cidr "$r" || die "bad range: $r"; done
fi

if has docker; then
  DOPT=$(check "Docker options" \
    compose "Compose: latest release from GitHub" ON \
    noipt   "iptables=false (containers then need the NAT task)" "$(has nat && echo ON || echo OFF)" \
    logs    "rotate container logs (3 x 50MB)" ON)
  MIRRORS=$(ask "Registry mirrors (space separated, empty = none)" "")
  DDNS=$(ask_valid "DNS servers for containers (empty = Docker default)" "8.8.8.8 8.8.4.4 1.1.1.1 1.0.0.1" valid_ips empty)
  for m in $MIRRORS; do [[ $m =~ ^https?://[a-zA-Z0-9._:/-]+$ ]] || die "bad mirror: $m"; done
  case $FAMILY:$ID in
    debian:*) d=$ID ;; rhel:rhel) d=rhel ;; rhel:*) d=centos ;; fedora:*) d=fedora ;; *) d="" ;;
  esac
  DREPO=""   # openSUSE and Arch ship Docker themselves
  [ -z "$d" ] || DREPO=$(ask "Docker package repository (change to use your own proxy)" "https://download.docker.com/linux/$d")
  DUSER=$(ask "User to add to the docker group (root-equivalent; empty = none)" "$ADMIN")
  if [ -n "$DUSER" ] && [ "$DUSER" = "${RUSER:-}" ]; then die "the jailed user cannot be in the docker group (root-equivalent)"; fi
  if opt "$DOPT" noipt && ! has nat; then warn "iptables=false without the NAT task: containers will have no outbound network"; fi
fi


if has fail2ban; then IGNORE=$(ask "Addresses fail2ban never bans (space separated)" "127.0.0.1/8"); fi
if has updates; then AUTO=$(radio "Automatic security updates" 0 "off" OFF  1 "on" ON); fi
if has sysctl; then SOPT=$(check "Tuning" base "network and file limits, BBR" ON  noipv6 "disable IPv6" OFF); fi

if { has ssh || has user; } && { [ -e "$DIR/ssh-extra.tar.gz" ] || [ -e "$DIR/ssh-extra" ]; }; then
  yesno "Install SSH keys and CA from ssh-extra in $DIR? Whoever wrote these files gets access to this server." || die "cancelled"
fi

yesno "Apply now?
Tasks: $SEL" || die "cancelled"

# =====================================================================
# 2. APPLY
# =====================================================================
exec > >(tee -a /var/log/server-init.log) 2>&1
trap 'rc=$?; [ $rc -eq 0 ] || echo "STOPPED before finishing (exit $rc). Read the error above and /var/log/server-init.log, then run again" >&2' EXIT

apt_ready=0
apt_update() { [ $apt_ready = 1 ] || { pkg_refresh; apt_ready=1; }; }   # any package manager
need() { apt_update; pkg_install "$@"; }

if has hostname; then
  step "Hostname"
  hostnamectl set-hostname "$NEWHOST"
  bak /etc/hosts
  if grep -q '^127\.0\.1\.1' /etc/hosts; then sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$NEWHOST/" /etc/hosts
  else printf '127.0.1.1\t%s\n' "$NEWHOST" >> /etc/hosts; fi
  if [ -d /etc/cloud/cloud.cfg.d ]; then
    printf 'preserve_hostname: true\nmanage_etc_hosts: false\n' > /etc/cloud/cloud.cfg.d/99-server-init-host.cfg
  fi
fi

set_dns() {
  if systemctl is-active --quiet systemd-resolved; then
    mkdir -p /etc/systemd/resolved.conf.d
    printf '[Resolve]\nDNS=%s\nDomains=~.\n' "$DNS" > /etc/systemd/resolved.conf.d/99-server-init.conf
    systemctl restart systemd-resolved
  elif [ $FAMILY != debian ] && nm_active; then   # NetworkManager would overwrite resolv.conf
    mkdir -p /etc/NetworkManager/conf.d
    printf '[global-dns-domain-*]\nservers=%s\n' "${DNS// /,}" > /etc/NetworkManager/conf.d/99-server-init-dns.conf
    systemctl reload NetworkManager
  else
    bak /etc/resolv.conf
    printf 'nameserver %s\n' $DNS > /etc/resolv.conf
  fi
}
if has dns; then step "DNS"; set_dns; fi

[ $FAMILY != debian ] || [ "${0##*/}" = change-ip ] || disable_cdrom

if has repos; then
  step "Repositories"
  if [ "$RMODE" = restore ]; then
    last=$(ls -d $BACKUPS/repos-* 2>/dev/null | sort | tail -n 1) || true
    if [ -n "$last" ]; then
      snapshot_apt; restore_apt "$last"
      if keep_or_revert "The restored configuration"; then rm -rf "$SNAP" "$last"; echo "Previous repositories restored"; fi
    else warn "no earlier repository backup to restore"; fi
  else
    before=""
    # step 1: disable dead third-party files and change the mirror together, then check once
    snapshot_apt
    for n in $TPALL; do
      f=$APT/sources.list.d/$n
      if opt "$TPON" "$n"; then [ -f "$f" ] || mv "$f.disabled" "$f"; else [ ! -f "$f" ] || mv "$f" "$f.disabled"; fi
    done
    if [ "$RMODE" != keep ]; then
      if [ -z "$SEC" ]; then warn "no security repository: this server will not receive security updates"; fi
      write_distro
    fi
    if apt_unchanged; then rm -rf "$SNAP"
    elif keep_or_revert "The repository change"; then before=$SNAP; fi
    # step 2: the new repository; needs curl, so it comes after the mirror works
    if [ -n "$ADDNAME" ]; then
      need curl ca-certificates
      snapshot_apt
      k=$(mktemp)
      if curl -fsSL --retry 3 "$AKEY" -o "$k"; then
        ext=gpg; if grep -q 'BEGIN PGP' "$k"; then ext=asc; fi
        install -D -m 644 "$k" "$APT/keyrings/$ADDNAME.$ext"
        {
          printf 'Types: deb\nURIs: %s\nSuites: %s\n' "$AURL" "$ASUITE"
          [[ $ASUITE == */ ]] || printf 'Components: %s\n' "$ACOMP"
          printf 'Signed-By: %s\n' "$APT/keyrings/$ADDNAME.$ext"
        } > "$APT/sources.list.d/$ADDNAME.sources"
        if keep_or_revert "Adding $ADDNAME" && [ -n "$before" ]; then rm -rf "$SNAP"; fi
      else
        rm -rf "$SNAP"; warn "signing key not downloadable, repository not added: $AKEY"
      fi
      rm -f "$k"
    fi
  fi
  apt_ready=0
fi

ensure_main_repo
if has packages || has ufw || has fail2ban; then extra_repos; fi

if has upgrade; then step "Upgrade"; apt_update; pkg_upgrade; fi

if has packages; then
  step "Packages"
  apt_update
  ok=()
  for p in $PKGS; do
    n=$(pkg_name "$p"); [ -n "$n" ] || continue
    if pkg_available "$n"; then ok+=("$p"); else warn "package not available here: $n"; fi
  done
  [ ${#ok[@]} -eq 0 ] || pkg_install "${ok[@]}"
fi

if has time; then
  step "Time and locale"
  need tzdata locales
  timedatectl set-timezone "$TZN"
  if [ -f /etc/locale.gen ]; then sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/; s/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen; fi
  case $FAMILY in
    debian) locale-gen en_US.UTF-8 >/dev/null 2>&1 || locale-gen; update-locale LANG=en_US.UTF-8 ;;
    arch) locale-gen; localectl set-locale LANG=en_US.UTF-8 ;;
    *) localectl set-locale LANG=en_US.UTF-8 ;;
  esac
  if [ -n "$NTP" ]; then
    if [ $FAMILY = debian ] && command -v chronyd >/dev/null; then
      mkdir -p /etc/chrony/sources.d
      printf 'server %s iburst prefer\n' $NTP > /etc/chrony/sources.d/server-init.sources
      systemctl restart chrony
    elif [ $FAMILY = rhel ] || [ $FAMILY = fedora ] || [ $FAMILY = suse ]; then
      need chrony
      f=/etc/chrony.conf
      [ -f $f ] || cp /usr/etc/chrony.conf $f 2>/dev/null || true
      bak $f; touch $f
      sed -i '/^# server-init begin/,/^# server-init end/d' $f
      { echo '# server-init begin'; printf 'server %s iburst prefer\n' $NTP; echo '# server-init end'; } >> $f
      systemctl enable chronyd; systemctl restart chronyd
    else
      [ $FAMILY = arch ] || need systemd-timesyncd
      mkdir -p /etc/systemd/timesyncd.conf.d
      printf '[Time]\nNTP=%s\nFallbackNTP=\n' "$NTP" > /etc/systemd/timesyncd.conf.d/99-server-init.conf
      systemctl enable systemd-timesyncd
      systemctl restart systemd-timesyncd
    fi
  fi
fi

if has shell; then
  step "Shell"
  need bash-completion
  f=/etc/bash.bashrc.local
  bak $f
  {
    echo '# written by server-init.sh'
    echo '[ -f /usr/share/bash-completion/bash_completion ] && . /usr/share/bash-completion/bash_completion'
    opt "$ALIASES" color && printf '%s\n' 'eval "$(dircolors -b)"' "alias ls='ls --color=auto'" \
      "alias grep='grep --color=auto'" "alias diff='diff --color=auto'" "alias ip='ip -color=auto'"
    opt "$ALIASES" ll    && echo "alias ll='ls -alh --color=auto'"
    opt "$ALIASES" human && printf '%s\n' "alias df='df -h'" "alias free='free -h'"
    opt "$ALIASES" ports && echo "alias ports='ss -tulpn'"
    opt "$ALIASES" safe  && printf '%s\n' "alias rm='rm -i'" "alias cp='cp -i'" "alias mv='mv -i'"
    opt "$ALIASES" history && cat <<'EOF'
HISTSIZE=-1
HISTFILESIZE=-1
HISTTIMEFORMAT='[%F %T] '
HISTFILE=~/.bash_eternal_history
shopt -s histappend
[[ ${PROMPT_COMMAND:-} == *'history -a'* ]] || PROMPT_COMMAND="${PROMPT_COMMAND:+$PROMPT_COMMAND; }history -a"
EOF
    opt "$ALIASES" prompt && cat <<'EOF'
# green user (red for root), yellow host, magenta path, [code] after a failed command
__si_prompt() {
  local rc=$? u='1;92' e=''
  [ "$EUID" -ne 0 ] || u='1;91'
  [ $rc -eq 0 ] || e="\[\033[1;91m\][$rc]\[\033[0m\] "
  PS1="$e\[\033[${u}m\]\u\[\033[0m\]@\[\033[1;93m\]\h\[\033[0m\]:\[\033[1;95m\]\w\[\033[0m\]\\\$ "
  return $rc
}
# must run first to see the real exit code
[[ ${PROMPT_COMMAND:-} == *__si_prompt* ]] || PROMPT_COMMAND="__si_prompt${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
EOF
    IFS=';' read -ra extra <<< "$MORE"
    for a in "${extra[@]}"; do
      a="${a#"${a%%[![:space:]]*}"}"; [ -n "$a" ] || continue
      if [[ $a =~ ^[A-Za-z0-9_.-]+=. ]]; then v=${a#*=}; printf "alias %s='%s'\n" "${a%%=*}" "${v//\'/\'\\\'\'}"
      else echo "WARNING: skipped bad alias: $a" >&2; fi
    done
    true
  } > $f
  # load it last, from every interactive shell, including users' own .bashrc
  for rc in /etc/bash.bashrc /etc/bashrc /etc/skel/.bashrc /root/.bashrc /home/*/.bashrc; do
    [ -f "$rc" ] || continue
    grep -q 'bash.bashrc.local' "$rc" || echo '[ -f /etc/bash.bashrc.local ] && . /etc/bash.bashrc.local' >> "$rc"
  done
fi

if has editors; then
  step "vim and tmux"
  need vim tmux
  mkdir -p /etc/vim
  bak /etc/vim/vimrc.local; bak /etc/tmux.conf
  printf '%s\n' 'let g:skip_defaults_vim = 1' 'syntax on' 'filetype plugin indent on' 'set number ruler showcmd' \
    'set expandtab tabstop=4 shiftwidth=4' 'set ignorecase smartcase incsearch hlsearch' \
    'set backspace=indent,eol,start' 'set mouse=' > /etc/vim/vimrc.local
  printf '%s\n' 'set -g mouse on' 'set -g history-limit 50000' 'set -g base-index 1' > /etc/tmux.conf
  if [ $FAMILY != debian ] && ! grep -qs '/etc/vim/vimrc.local' /etc/vimrc; then
    bak /etc/vimrc
    echo "if filereadable('/etc/vim/vimrc.local') | source /etc/vim/vimrc.local | endif" >> /etc/vimrc
  fi
fi

if has motd; then
  step "Banner"
  bak /etc/motd
  if [ -z "$MOTD" ]; then
    MOTD=$(default_banner)
    # cyan art, yellow text
    { printf '\n\033[1;36m'; default_banner | head -n 5; printf '\033[1;33m'; default_banner | tail -n +6; printf '\033[0m\n'; } > /etc/motd
  else
    printf '\n%s\n\n' "$MOTD" > /etc/motd
  fi
  info=/etc/update-motd.d/50-server-info
  [ $FAMILY = debian ] || info=/usr/local/bin/server-info
  if opt "$MOTDOPT" info; then
    mkdir -p "${info%/*}"
    cat > $info <<'EOF'
#!/bin/sh
# written by server-init.sh
. /etc/os-release
printf '  Host : %s (%s, kernel %s)\n' "$(uname -n)" "$PRETTY_NAME" "$(uname -r)"
printf '  IP   : %s\n' "$(ip -4 -o addr show scope global | awk '{sub("/.*","",$4); print $4; exit}')"
printf '  Up   : %s, load %s\n' "$(uptime -p | sed 's/^up //')" "$(cut -d' ' -f1-3 /proc/loadavg)"
printf '  RAM  : %s\n' "$(free -h | awk '/^Mem:/{print $3" / "$2}')"
printf '  Disk : %s\n' "$(df -h / | awk 'NR==2{print $3" / "$2" ("$5")"}')"
EOF
    chmod 755 $info
    [ $FAMILY = debian ] || echo 'case $- in *i*) /usr/local/bin/server-info ;; esac' > /etc/profile.d/server-info.sh
  else rm -f $info /etc/profile.d/server-info.sh; fi
fi

add_key() { # user key-line
  local home; home=$(getent passwd "$1" | cut -d: -f6)
  [ -n "$home" ] || return 0
  install -d -m 700 -o "$1" -g "$(id -gn "$1")" "$home/.ssh"
  touch "$home/.ssh/authorized_keys"
  grep -qxF -- "$2" "$home/.ssh/authorized_keys" || printf '%s\n' "$2" >> "$home/.ssh/authorized_keys"
  chown "$1:$(id -gn "$1")" "$home/.ssh/authorized_keys"; chmod 600 "$home/.ssh/authorized_keys"
}

if has user; then
  step "User $ADMIN"
  need sudo
  id "$ADMIN" >/dev/null 2>&1 || useradd -m -s /bin/bash "$ADMIN"
  if [ $FAMILY != debian ]; then   # the wheel rule is off or asks for root's password on some distributions
    getent group wheel >/dev/null || groupadd wheel
    t=$(mktemp); echo '%wheel ALL=(ALL) ALL' > "$t"
    [ $FAMILY != suse ] || echo 'Defaults:%wheel !targetpw' >> "$t"
    visudo -cf "$t" >/dev/null && install -m 440 "$t" /etc/sudoers.d/00-server-init-wheel; rm -f "$t"
  fi
  if opt "$UOPT" sudo; then usermod -aG $ADMGRP "$ADMIN"; fi
  if opt "$UOPT" nopass; then
    t=$(mktemp); echo "$ADMIN ALL=(ALL) NOPASSWD:ALL" > "$t"
    visudo -cf "$t" >/dev/null && install -m 440 "$t" "/etc/sudoers.d/$ADMIN"; rm -f "$t"
  fi
  if [ -n "$PUBKEY" ]; then add_key "$ADMIN" "$PUBKEY"; fi
  if opt "$UOPT" passwd; then passwd "$ADMIN" </dev/tty >/dev/tty 2>&1 || warn "password not set for $ADMIN"; fi
fi

jail_key() { # key-line
  local f=/etc/ssh/jail_keys/$RUSER
  install -d -m 755 /etc/ssh/jail_keys; touch "$f"; chmod 644 "$f"
  grep -qxF -- "$1" "$f" || printf '%s\n' "$1" >> "$f"
}

# optional SSH material next to the script
if has ssh || has user; then
  X=$(mktemp -d)
  if [ -f "$DIR/ssh-extra.tar.gz" ]; then tar -xzf "$DIR/ssh-extra.tar.gz" -C "$X" --no-same-owner
  elif [ -d "$DIR/ssh-extra" ]; then cp -R "$DIR/ssh-extra/." "$X/"; fi
  plain() { [ -f "$1" ] && [ ! -L "$1" ]; }
  if has ssh; then
    mkdir -p /etc/ssh
    for n in ca.pub revoked_keys; do
      if plain "$X/etc/ssh/$n"; then install -m 644 "$X/etc/ssh/$n" "/etc/ssh/$n"; fi
    done
    if [ -d "$X/etc/ssh/auth_principals" ]; then
      install -d -m 755 /etc/ssh/auth_principals
      for p in "$X"/etc/ssh/auth_principals/*; do
        if plain "$p"; then install -m 644 "$p" /etc/ssh/auth_principals/; fi
      done
    fi
  fi
  for src in "$X/root" "$X"/home/*; do
    u=${src##*/}
    if plain "$src/.ssh/authorized_keys"; then
      if [ "$u" = "${RUSER:-}" ]; then put=jail_key; elif id "$u" >/dev/null 2>&1; then put="add_key $u"; else continue; fi
      while IFS= read -r line; do [[ $line =~ ^[[:space:]]*(#|$) ]] || $put "$line"; done < "$src/.ssh/authorized_keys"
    fi
  done
  rm -rf "$X"
fi

if has identity; then
  step "New machine identity"
  if command -v ssh-keygen >/dev/null; then rm -f /etc/ssh/ssh_host_*; ssh-keygen -A; fi
  rm -f /etc/machine-id /var/lib/dbus/machine-id; systemd-machine-id-setup
fi

# would someone still be able to log in with the chosen SSH settings?
can_login() {
  local u home
  if [ "$ROOTLOGIN" != no ] && { ssh-keygen -lf /root/.ssh/authorized_keys >/dev/null 2>&1 ||
       { [ -s /etc/ssh/ca.pub ] && [ -s /etc/ssh/auth_principals/root ]; }; }; then return 0; fi
  if [ "$PWAUTH" = yes ] && [ "$ROOTLOGIN" = yes ] && [[ $(passwd -S root | awk '{print $2}') =~ ^PS?$ ]]; then return 0; fi
  while IFS=: read -r u _ uid _ _ home _; do
    ((uid >= 1000 && uid < 60000)) || continue
    [ "$u" != "${RUSER:-}" ] || continue   # the jailed user is not a way in
    ssh-keygen -lf "$home/.ssh/authorized_keys" >/dev/null 2>&1 && return 0
    [ "$PWAUTH" = yes ] && [[ $(passwd -S "$u" | awk '{print $2}') =~ ^PS?$ ]] && return 0
  done < /etc/passwd
  return 1
}

selinux_port() { # tell SELinux about a non-default SSH port
  if ! selinux_on || [ "$PORT" = 22 ]; then return 0; fi
  need policycoreutils-python-utils || return 1
  semanage port -a -t ssh_port_t -p tcp "$PORT" 2>/dev/null || semanage port -m -t ssh_port_t -p tcp "$PORT"
}

SSH_PORTS=""
if has ssh || has ufw || has fail2ban; then SSH_PORTS=$(ssh_port_now) || die "cannot read the SSH port: check 'sshd -T' first"; fi
if has ssh; then
  step "SSH"
  need openssh-server
  if ! can_login; then
    warn "SSH settings NOT changed: no account could log in afterwards. Add a key (user task or ssh-extra) and run again."
  else
    main=/etc/ssh/sshd_config; drop=/etc/ssh/sshd_config.d/00-server-init.conf
    [ -f $main ] || cp /usr/etc/ssh/sshd_config $main   # openSUSE keeps the vendor file in /usr/etc
    ssh-keygen -A >/dev/null
    bak $main; bak $drop; mkdir -p /etc/ssh/sshd_config.d /run/sshd
    grep -qE '^Include /etc/ssh/sshd_config\.d/' $main || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' $main
    sed -i -E 's/^[[:space:]]*Port[[:space:]]/#&/' $main   # Port lines add up, so keep only ours
    {
      echo "Port $PORT"
      echo "PermitRootLogin $ROOTLOGIN"
      echo "PasswordAuthentication $PWAUTH"
      echo "KbdInteractiveAuthentication no"
      echo "PermitEmptyPasswords no"
      echo "X11Forwarding $(opt "$SSHF" x11 && echo yes || echo no)"
      echo "AllowAgentForwarding $(opt "$SSHF" agent && echo yes || echo no)"
      case $FAMILY in rhel|fedora) echo "PrintMotd no" ;; *) echo "PrintMotd yes" ;; esac   # PAM prints it there
      echo "AcceptEnv LANG LC_*"
      echo "UseDNS no"
      if [ -s /etc/ssh/ca.pub ]; then
        [ -f /etc/ssh/revoked_keys ] || install -m 644 /dev/null /etc/ssh/revoked_keys
        echo "TrustedUserCAKeys /etc/ssh/ca.pub"
        echo "AuthorizedPrincipalsFile /etc/ssh/auth_principals/%u"
        echo "RevokedKeys /etc/ssh/revoked_keys"
      fi
      # Match must stay last in this file
      if [ -n "$RUSER" ]; then
        printf 'Match User %s\n' "$RUSER"
        printf '    %s\n' 'X11Forwarding no' 'GatewayPorts no' 'PermitTTY no' 'Banner none' \
          'AuthenticationMethods publickey' 'AuthorizedKeysFile /etc/ssh/jail_keys/%u' \
          'AllowAgentForwarding no' 'AllowStreamLocalForwarding no' 'PermitTunnel no' 'PermitUserRC no'
        if [ "$JMODE" = sftp ]; then
          printf '    %s\n' 'AllowTcpForwarding no' 'ChrootDirectory /srv/jail/%u' 'ForceCommand internal-sftp -d /files'
        else
          printf '    %s\n' 'AllowTcpForwarding local' "PermitOpen $TARGETS" 'MaxSessions 0' 'ForceCommand /usr/sbin/nologin'
        fi
      fi
    } > $drop
    if $SSHD -t && selinux_port; then
      if opt "$SSHF" x11; then need xauth; fi
      if [ -n "$RUSER" ]; then
        id "$RUSER" >/dev/null 2>&1 || useradd -m -s /usr/sbin/nologin "$RUSER"
        usermod -s /usr/sbin/nologin -p '*' "$RUSER"   # '*' = no password, key login still works
        if [ -n "$JKEY" ]; then jail_key "$JKEY"; fi
        if [ "$JMODE" = sftp ]; then
          # sshd requires the jail itself to be root-owned; only files/ is writable
          install -d -o root -g root -m 755 /srv/jail "/srv/jail/$RUSER"
          install -d -o "$RUSER" -g "$(id -gn "$RUSER")" -m 750 "/srv/jail/$RUSER/files"
        fi
        [ -s "/etc/ssh/jail_keys/$RUSER" ] || warn "$RUSER has no key yet: add one to /etc/ssh/jail_keys/$RUSER"
      fi
      if command -v ufw >/dev/null; then ufw allow "$PORT"; fi
      if selinux_on; then restorecon -RF /etc/ssh; [ ! -d /srv/jail ] || restorecon -R /srv/jail; fi
      if systemctl is-active --quiet firewalld; then firewall-cmd --permanent --add-port="$PORT/tcp"; firewall-cmd --reload; fi
      systemctl daemon-reload
      if [ $FAMILY = debian ]; then
        if systemctl is-active --quiet ssh.socket; then systemctl restart ssh.socket; fi
      else
        # these sockets have their own port setting, so run the service instead
        if systemctl is-active --quiet sshd.socket; then systemctl disable --now sshd.socket; fi
        systemctl enable sshd
      fi
      systemctl restart $SVC
      SSH_PORTS=$PORT
      # sshd prints /etc/motd now (PrintMotd), so stop PAM printing it a second time
      pam=/etc/pam.d/sshd
      if [ -f $pam ]; then bak $pam; sed -i -E '/^session[[:space:]]+optional[[:space:]]+pam_motd\.so[[:space:]]+noupdate/s/^/#/' $pam; fi
    else
      cp -a "$main.bak-$TS" $main
      if [ -e "$drop.bak-$TS" ]; then cp -a "$drop.bak-$TS" $drop; else rm -f $drop; fi
      warn "the new SSH settings were rejected (sshd or SELinux); old ones restored"
    fi
  fi
fi

if has motd; then
  drop=/etc/ssh/sshd_config.d/10-server-init-banner.conf
  if opt "$MOTDOPT" prelogin; then
    step "Pre-login banner"
    need openssh-server
    # plain ASCII: clients may show colors and emoji as escape codes
    bak /etc/issue.net
    printf '%s\n' "$MOTD" | sed 's/\x1b\[[0-9;]*m//g' | LC_ALL=C tr -cd '\11\12\40-\176' > /etc/issue.net
    mkdir -p /etc/ssh/sshd_config.d /run/sshd
    [ -f /etc/ssh/sshd_config ] || cp /usr/etc/ssh/sshd_config /etc/ssh/sshd_config
    bak /etc/ssh/sshd_config
    grep -qE '^Include /etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
    echo 'Banner /etc/issue.net' > $drop
    if $SSHD -t; then systemctl reload $SVC || systemctl restart $SVC
    else rm -f $drop; warn "sshd rejected the banner setting; removed"; fi
  elif [ -f $drop ]; then
    rm -f $drop; systemctl reload $SVC || true
  fi
fi

if has ufw; then
  step "Firewall"
  apt_update
  if ! pkg_available ufw; then
    warn "ufw is not available here: firewall NOT changed"
  else
    need ufw
    for p in $SSH_PORTS; do ufw allow "$p"; done
    for p in $PORTS; do ufw allow "${p%/*}/${p#*/}"; done
    for r in $RANGES; do ufw route allow from "$r"; done
    ufw default deny incoming
    ufw default allow outgoing
    ufw default deny routed
    ufw logging low
    # one firewall only; the SSH rule is already stored in ufw
    if systemctl is-active --quiet firewalld || systemctl is-enabled --quiet firewalld 2>/dev/null; then systemctl disable --now firewalld; fi
    ufw --force enable
    [ $FAMILY = debian ] || systemctl enable ufw
  fi
fi

if has nat; then
  step "NAT"
  command -v iptables >/dev/null || need iptables
  if systemctl is-active --quiet firewalld; then warn "firewalld is active: check that it allows forwarding for the NAT ranges"; fi
  echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-server-init-forward.conf
  sysctl -q -w net.ipv4.ip_forward=1
  cat > /usr/local/sbin/docker-nat <<EOF
#!/bin/sh
# written by server-init.sh; safe to run repeatedly
add() { iptables -t nat -C POSTROUTING "\$@" 2>/dev/null || iptables -t nat -A POSTROUTING "\$@"; }
for n in $RANGES; do
  add -s "\$n" -d 224.0.0.0/24 -j RETURN
  add -s "\$n" -d 255.255.255.255/32 -j RETURN
  add -s "\$n" ! -d "\$n" -p tcp -j MASQUERADE --to-ports 1024-65535
  add -s "\$n" ! -d "\$n" -p udp -j MASQUERADE --to-ports 1024-65535
  add -s "\$n" ! -d "\$n" -j MASQUERADE
done
EOF
  chmod 755 /usr/local/sbin/docker-nat
  printf '%s\n' '[Unit]' 'Description=NAT for container networks' 'After=network-pre.target ufw.service' '' \
    '[Service]' 'Type=oneshot' 'RemainAfterExit=yes' 'ExecStart=/usr/local/sbin/docker-nat' '' \
    '[Install]' 'WantedBy=multi-user.target' > /etc/systemd/system/docker-nat.service
  systemctl daemon-reload
  systemctl enable docker-nat.service
  systemctl restart docker-nat.service
fi

if has docker; then
  step "Docker"
  need ca-certificates curl
  install -d -m 755 /etc/docker
  bak /etc/docker/daemon.json
  j=()
  opt "$DOPT" noipt && j+=('"iptables": false')
  opt "$DOPT" logs  && j+=('"log-driver": "json-file"' '"log-opts": {"max-size": "50m", "max-file": "3"}')
  if [ -n "$DDNS" ]; then d=$(printf '"%s", ' $DDNS); j+=("\"dns\": [${d%, }]"); fi
  j+=('"max-concurrent-uploads": 5' '"max-concurrent-downloads": 5')
  if [ -n "$MIRRORS" ]; then m=$(printf '"%s", ' $MIRRORS); j+=("\"registry-mirrors\": [${m%, }]"); fi
  { echo '{'; for i in "${!j[@]}"; do printf '  %s%s\n' "${j[i]}" "$([ "$i" -lt $((${#j[@]} - 1)) ] && echo ,)"; done; echo '}'; } > /etc/docker/daemon.json
  got=0
  case $FAMILY in
    debian)
      install -d -m 755 /etc/apt/keyrings
      if curl -fsSL --retry 3 "$DREPO/gpg" -o /etc/apt/keyrings/docker.asc; then
        for f in /etc/apt/sources.list.d/*; do
          case $f in */docker.list) ;; *.list|*.sources) if grep -qF -- "$DREPO" "$f"; then mv "$f" "$f.disabled"; fi ;; esac
        done
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] $DREPO $VERSION_CODENAME stable" \
          > /etc/apt/sources.list.d/docker.list
        apt_ready=0
        need docker-ce docker-ce-cli containerd.io docker-buildx-plugin
        got=1
      else warn "Docker repository unreachable ($DREPO): Docker not installed"; fi ;;
    rhel|fedora)
      if curl -fsSL --retry 3 "$DREPO/gpg" -o /dev/null; then
        printf '[docker-ce-stable]\nname=Docker CE\nbaseurl=%s/$releasever/$basearch/stable\nenabled=1\ngpgcheck=1\ngpgkey=%s/gpg\n' \
          "$DREPO" "$DREPO" > /etc/yum.repos.d/docker-ce.repo
        apt_ready=0
        if need docker-ce docker-ce-cli containerd.io docker-buildx-plugin; then got=1
        else warn "Docker did not install (podman or runc from the distribution can conflict with it)"; fi
      else warn "Docker repository unreachable ($DREPO): Docker not installed"; fi ;;
    *) need docker docker-buildx; got=1 ;;
  esac
  if [ $got = 1 ]; then
    systemctl enable docker; systemctl restart docker
    if [ -n "$DUSER" ]; then
      if id "$DUSER" >/dev/null 2>&1; then usermod -aG docker "$DUSER"; else warn "no such user for docker group: $DUSER"; fi
    fi
    if opt "$DOPT" compose; then
      url="https://github.com/docker/compose/releases/latest/download/docker-compose-linux-$(uname -m)"
      t=$(mktemp -d)
      if curl -fsSL --retry 3 "$url" -o "$t/bin" && curl -fsSL --retry 3 "$url.sha256" -o "$t/sum" &&
         [ "$(awk '{print $1}' "$t/sum")" = "$(sha256sum "$t/bin" | awk '{print $1}')" ]; then
        install -D -m 755 "$t/bin" /usr/local/lib/docker/cli-plugins/docker-compose
        ln -sfn /usr/local/lib/docker/cli-plugins/docker-compose /usr/local/bin/docker-compose
      else warn "Compose download or checksum failed; run the script again with only Docker selected"; fi
      rm -rf "$t"
    fi
  fi
fi


if has fail2ban; then
  step "fail2ban"
  apt_update
  if ! pkg_available "$(pkg_name fail2ban)"; then
    warn "fail2ban is not available here: not installed"
  else
    need fail2ban python3-systemd
    bak /etc/fail2ban/jail.local
    printf '[sshd]\nenabled  = true\nbackend  = systemd\nport     = %s\nignoreip = %s\nmaxretry = 5\nfindtime = 10m\nbantime  = 1h\n' \
      "$(echo $SSH_PORTS | tr ' ' ',')" "$IGNORE" > /etc/fail2ban/jail.local
    if [ $FAMILY != debian ]; then   # ban through the firewall that is actually running
      if systemctl is-active --quiet firewalld; then echo 'banaction = firewallcmd-rich-rules'; else echo 'banaction = iptables-multiport'; fi \
        >> /etc/fail2ban/jail.local
    fi
    systemctl enable fail2ban; systemctl restart fail2ban
  fi
fi

if has sysctl; then
  step "Kernel tuning"
  f=/etc/sysctl.d/95-server-init.conf
  bak $f; : > $f
  if opt "$SOPT" base; then cat >> $f <<'EOF'
fs.file-max = 2097152
fs.nr_open = 2097152
fs.aio-max-nr = 1048576
fs.inotify.max_user_watches = 524288
vm.max_map_count = 262144
vm.swappiness = 5
net.core.somaxconn = 65535
net.core.netdev_max_backlog = 250000
net.core.rmem_max = 33554432
net.core.wmem_max = 33554432
net.ipv4.tcp_rmem = 8192 87380 33554432
net.ipv4.tcp_wmem = 8192 65536 33554432
net.ipv4.ip_local_port_range = 2000 65535
net.ipv4.tcp_max_syn_backlog = 65536
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_fin_timeout = 10
net.ipv4.tcp_keepalive_time = 300
net.ipv4.tcp_keepalive_intvl = 5
net.ipv4.tcp_keepalive_probes = 5
net.ipv4.tcp_tw_reuse = 1
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
  fi
  if opt "$SOPT" noipv6; then printf 'net.ipv6.conf.%s.disable_ipv6 = 1\n' all default lo >> $f; fi
  sysctl -q -p $f || warn "some sysctl values were rejected (see above)"
fi

if has journal; then
  step "Journal limit"
  mkdir -p /etc/systemd/journald.conf.d
  printf '[Journal]\nSystemMaxUse=500M\n' > /etc/systemd/journald.conf.d/99-server-init.conf
  systemctl restart systemd-journald
fi

if has updates; then
  step "Automatic updates"
  if [ $FAMILY = debian ]; then
    if [ "$AUTO" = 1 ]; then need unattended-upgrades; fi
    printf 'APT::Periodic::Update-Package-Lists "%s";\nAPT::Periodic::Unattended-Upgrade "%s";\n' "$AUTO" "$AUTO" \
      > /etc/apt/apt.conf.d/20auto-upgrades
  else
    if [ $FAMILY = fedora ]; then p=dnf5-plugin-automatic t=dnf5-automatic.timer
    else p=dnf-automatic t=dnf-automatic.timer; fi
    if [ "$AUTO" = 1 ]; then
      need $p
      kind=security
      if [ "$ID" = centos ]; then kind=default; warn "CentOS Stream has no security metadata: all updates will be applied automatically"; fi
      mkdir -p /etc/dnf; bak /etc/dnf/automatic.conf
      printf '[commands]\nupgrade_type = %s\napply_updates = yes\n' "$kind" > /etc/dnf/automatic.conf
      systemctl enable --now $t
    else systemctl disable --now $t 2>/dev/null || true; fi
  fi
fi

if has grub; then
  step "GRUB"
  if [ $FAMILY = debian ]; then
    mkdir -p /etc/default/grub.d
    echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT mitigations=off"' > /etc/default/grub.d/99-server-init.cfg
    update-grub
  else
    grubby --update-kernel=ALL --args=mitigations=off
  fi
fi

# network last: files only, applied on reboot, so this session stays connected
if has network; then
  step "Network"
  if [ $FAMILY != debian ]; then
    con=$(nmcli -g GENERAL.CONNECTION device show "$IFACE") || con=""
    if [ -n "$con" ]; then
      nmcli connection modify "$con" ipv4.method manual ipv4.addresses "$ADDR" ipv4.gateway "$GW" \
        ipv4.dns "${NDNS// /,}" ipv4.routes "${RNET:+$RNET $RVIA}"
    else warn "no NetworkManager connection on $IFACE: network not changed"; fi
  elif command -v netplan >/dev/null; then
    old=()
    for f in /etc/netplan/*.yaml; do [ -e "$f" ] && { mv "$f" "$f.bak-$TS"; old+=("$f"); }; done
    f=/etc/netplan/99-server-init.yaml
    {
      printf 'network:\n  version: 2\n  ethernets:\n    %s:\n      dhcp4: false\n      addresses: [%s]\n' "$IFACE" "$ADDR"
      printf '      nameservers:\n        addresses: [%s]\n' "$(echo $NDNS | sed 's/ /, /g')"
      if [ -n "$GW$RNET" ]; then
        echo '      routes:'
        [ -z "$GW" ]   || printf '        - to: default\n          via: %s\n' "$GW"
        [ -z "$RNET" ] || printf '        - to: %s\n          via: %s\n' "$RNET" "$RVIA"
      fi
    } > $f
    chmod 600 $f
    if netplan generate; then
      if [ -d /etc/cloud/cloud.cfg.d ]; then echo 'network: {config: disabled}' > /etc/cloud/cloud.cfg.d/99-server-init-net.cfg; fi
    else
      rm -f $f; for o in "${old[@]}"; do mv "$o.bak-$TS" "$o"; done
      warn "netplan rejected the configuration; old files restored"
    fi
  elif [ -f /etc/network/interfaces ]; then
    bak /etc/network/interfaces
    {
      printf 'source /etc/network/interfaces.d/*\n\nauto lo\niface lo inet loopback\n\n'
      printf 'auto %s\niface %s inet static\n    address %s\n' "$IFACE" "$IFACE" "$ADDR"
      [ -z "$GW" ] || printf '    gateway %s\n' "$GW"
      printf '    dns-nameservers %s\n' "$NDNS"
      if [ -n "$RNET" ]; then
        printf '    post-up ip route add %s via %s dev %s\n' "$RNET" "$RVIA" "$IFACE"
        printf '    pre-down ip route del %s via %s dev %s\n' "$RNET" "$RVIA" "$IFACE"
      fi
    } > /etc/network/interfaces
    # dns-nameservers only works with resolvconf installed
    if ! has dns && ! command -v resolvconf >/dev/null; then DNS=$NDNS; set_dns; fi
  else
    warn "neither netplan nor /etc/network/interfaces found: network not changed"
  fi
  if [ "$(readlink -f "$0")" != /usr/local/sbin/change-ip ]; then install -m 755 "$0" /usr/local/sbin/change-ip; fi
fi

step "Done"
if [ ${#WARNINGS[@]} -gt 0 ]; then printf 'WARNING: %s\n' "${WARNINGS[@]}"; fi
echo "Log: /var/log/server-init.log"
echo "Before closing this session, open a second SSH session to test login. Then reboot."
