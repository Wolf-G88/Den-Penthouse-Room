#!/bin/bash
# Signs the Release file next to this script with the Wolf Tech repository key.
# Run it on the computer that has the key:
#   sign.sh [THE_KEY.asc]
# The key is only read, into a folder in memory that is wiped at the end. What
# comes out, InRelease and Release.gpg, is public.
set -euo pipefail
key=${1:-"$HOME/Documents/Idea/Den Penthouse/signing-key-private/den-penthouse-signing-key.asc"}
print=${DEN_ROOM_KEY:-80E3DEC0766B1479FB0EDA3E6F46AEAB7B88B591}
cd "$(dirname "$0")"
command -v gpg >/dev/null || { echo "gpg is missing: sudo apt install gpg"; exit 1; }
[ -r "$key" ] || { echo "The key is not at: $key"; exit 1; }
grep -qx "Origin: Den Penthouse Room" Release || { echo "Release is not Den Penthouse Room's"; exit 1; }
d=$(mktemp -d -p "${XDG_RUNTIME_DIR:-/dev/shm}")
export GNUPGHOME=$d
trap 'gpgconf --kill all 2>/dev/null || true; rm -rf "$d"' EXIT
gpg --batch --quiet --import "$key"
rm -f InRelease Release.gpg
gpg --quiet --yes -u "$print" --clearsign -o InRelease Release
gpg --quiet --yes -u "$print" --armor --detach-sign -o Release.gpg Release
gpg --quiet --verify InRelease 2>/dev/null
gpg --quiet --verify Release.gpg Release 2>/dev/null
echo "Signed. Tell Claude it is done."
