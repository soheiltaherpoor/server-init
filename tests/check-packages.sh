#!/usr/bin/env bash
# every package the menu offers must be installable on this distribution
set -euo pipefail
cd "$(dirname "$0")/.."
. /etc/os-release
if [ "$ID" = debian ]; then sed -i 's/^Components: main.*/Components: main contrib non-free non-free-firmware/' /etc/apt/sources.list.d/debian.sources; fi
apt-get update -qq
list=$(sed -n '/^  for p in bash-completion/,/; do$/p' server-init.sh | tr -d '\\' | sed 's/^ *for p in//; s/; do$//')
missing=0 n=0
for p in $list; do
  n=$((n + 1))
  [[ $(apt-cache policy "$p") =~ Candidate:\ [^\(] ]] || { echo "not available: $p"; missing=1; }
done
echo "$n packages checked on $PRETTY_NAME"
[ "$n" -gt 50 ] && [ $missing = 0 ]
