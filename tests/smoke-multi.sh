#!/usr/bin/env bash
# real run of the package, shell and editor tasks in a throwaway container; menus are faked
set -euo pipefail
[ -f /.dockerenv ] || { echo "run this only inside a disposable container" >&2; exit 1; }
cd "$(dirname "$0")/.."
cat > /usr/local/bin/whiptail <<'FAKE'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do case $1 in
  --title|--backtitle) shift 2 ;;
  --separate-output) shift ;;
  --checklist) text=$2; shift 5
    case $text in "What should"*) printf '%s\n' packages shell editors >&2; exit 0 ;; esac
    while [ $# -ge 3 ]; do if [ "$3" = ON ]; then echo "$1" >&2; fi; shift 3; done; exit 0 ;;
  --inputbox) printf %s "${6-}" >&2; exit 0 ;;
  --yesno) exit 0 ;;
  *) shift ;;
esac; done
FAKE

chmod +x /usr/local/bin/whiptail
bash multi-distro-server-init.sh
for c in sudo vim tmux curl; do command -v $c >/dev/null || { echo "missing after run: $c"; exit 1; }; done
echo "smoke test passed"
