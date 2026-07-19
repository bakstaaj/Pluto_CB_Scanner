#!/bin/bash
set -euo pipefail

PATH="/ucrt64/bin:/usr/bin:/bin:$PATH"
export PATH

PLUTO_HOST="${PLUTO_HOST:-192.168.2.1}"
PLUTO_USER="${PLUTO_USER:-root}"
CRED_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/pluto-cb-scanner"
CRED_FILE="$CRED_DIR/deploy.env"

printf 'Target: %s@%s\n1) Install SSH key (recommended)\n2) Store project password for sshpass\n' "$PLUTO_USER" "$PLUTO_HOST"
read -rp "Choose 1 or 2: " choice
case "$choice" in
  1)
    key="$HOME/.ssh/id_ed25519"
    [ -f "$key" ] || ssh-keygen -t ed25519 -f "$key" -N ""
    pubkey="$(cat "$key.pub")"
    ssh "$PLUTO_USER@$PLUTO_HOST" "mkdir -p ~/.ssh; chmod 700 ~/.ssh; grep -qF '$pubkey' ~/.ssh/authorized_keys 2>/dev/null || printf '%s\n' '$pubkey' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys"
    ssh -o PasswordAuthentication=no -o BatchMode=yes "$PLUTO_USER@$PLUTO_HOST" true
    echo "SSH key login verified."
    ;;
  2)
    mkdir -p "$CRED_DIR"
    chmod 700 "$CRED_DIR"
    read -rsp "Pluto password: " password
    echo
    (umask 177; printf 'PLUTO_PASS=%q\n' "$password" > "$CRED_FILE")
    unset password
    echo "Saved to $CRED_FILE; install sshpass if it is not already available."
    ;;
  *) echo "Invalid choice" >&2; exit 2 ;;
esac
