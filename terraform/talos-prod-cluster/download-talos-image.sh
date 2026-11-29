#!/usr/bin/env bash
# download-talos-image.sh [PVE_NODE]
#
# Manual fallback for staging the production Talos Image Factory disk image on a
# Proxmox host. Terraform should normally manage this via
# proxmox_virtual_environment_download_file. Keep this script for the #7 class of
# provider/connectivity failures and for emergency node rebuilds.
#
# When PVE_NODE is given (e.g. "pve-prod-2"), the script SSHes to root@<PVE_NODE>
# and runs itself there. When called without arguments it runs locally on the PVE
# node itself.
set -euo pipefail

if [[ -n "${1:-}" ]]; then
  ssh "root@${1}" 'bash -s' < "$0"
  exit $?
fi

# Must match the Terraform talos_image_factory_schematic resource.
SCHEMATIC="53513e54bb39202f35694412577a6bc53d484744d35a126e5d42ef34785c0d83"
VERSION="v1.12.6"
DEST_DIR="/var/lib/vz/template/iso"
FILENAME="talos-${SCHEMATIC}-${VERSION}.img"
DEST="${DEST_DIR}/${FILENAME}"
URL="https://factory.talos.dev/image/${SCHEMATIC}/${VERSION}/metal-amd64.raw.zst"

if ! command -v zstd &>/dev/null; then
  echo "Installing zstd..."
  apt-get update -qq
  apt-get install -y zstd -qq
fi

if [[ -f "$DEST" ]]; then
  echo "Image already present: ${DEST}"
  echo "Delete the file and re-run to force a fresh download."
  exit 0
fi

mkdir -p "${DEST_DIR}"

echo "Downloading production Talos ${VERSION} (schematic: ${SCHEMATIC:0:12}…)"
echo "  Source: ${URL}"
echo "  Dest:   ${DEST}"
echo ""

curl -L --progress-bar "${URL}" | zstd -d > "${DEST}"

echo ""
echo "Done. Image written to ${DEST}"
echo "Terraform file_id reference: local:iso/${FILENAME}"
