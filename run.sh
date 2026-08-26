#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

BOX=pt

# --rebuild derruba imagem e box antes de seguir o fluxo normal. Existe porque o
# resto do script é idempotente por design (não recria o que já existe), então
# mudar o Dockerfile ou o wrapper sem isso não teria efeito.
REBUILD=0
if [[ "${1:-}" == "--rebuild" ]]; then
  REBUILD=1
  shift
fi

PT_DEB="$(ls CiscoPacketTracer*.deb 2>/dev/null | head -1 || true)"
[[ -n "$PT_DEB" ]] || {
  echo "Falta o .deb do Packet Tracer nesta pasta (baixe em netacad.com)." >&2
  exit 1
}

PT_VER="$(grep -oP '_\K[0-9]{3}(?=_)' <<< "$PT_DEB" || echo latest)"
TAG="localhost/packettracer:${PT_VER}"

if (( REBUILD )); then
  distrobox rm -f "$BOX" >/dev/null 2>&1 || true
  podman rmi -f "$TAG"   >/dev/null 2>&1 || true
fi

# build só se a imagem ainda não existe
podman image exists "$TAG" || podman build -t "$TAG" .

# cria a box só se ainda não existe
if ! podman container exists "$BOX"; then
  NV=()
  command -v nvidia-smi &>/dev/null && NV=(--nvidia)
  distrobox create --name "$BOX" --image "$TAG" \
    --home "$HOME/.local/share/packettracer" "${NV[@]}"
fi

# .desktop no host, idempotente
APPS="$HOME/.local/share/applications"
mkdir -p "$APPS"
cat > "$APPS/packettracer.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Cisco Packet Tracer
Exec=distrobox enter pt -- pt %f
Terminal=false
Categories=Education;Network;
MimeType=application/x-pkt;
EOF
update-desktop-database "$APPS" 2>/dev/null || true

exec distrobox enter "$BOX" -- pt "$@"
