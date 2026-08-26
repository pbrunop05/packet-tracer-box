# ─── Estágio 1: descartável, só existe para extrair o AppImage ───────────────
#
# O .deb é um envelope para um único arquivo, /opt/pt/packettracer.AppImage. E o
# AppImage é um squashfs com um runtime estático na frente — `--appimage-extract`
# é feito por esse runtime, não pelo FUSE. Por isso este estágio funciona num
# ubuntu pelado, sem libfuse2, sem fusermount e sem /dev/fuse.
#
# Nada daqui vai para a imagem final além da árvore extraída: os ~400 MB do .deb
# ficam nesta camada descartável.
FROM ubuntu:24.04 AS extract
COPY CiscoPacketTracer*.deb /pt.deb
RUN dpkg-deb -x /pt.deb /deb && \
    cd /deb/opt/pt && \
    ./packettracer.AppImage --appimage-extract > /dev/null && \
    mv squashfs-root /appdir

# ─── Estágio 2: a imagem final ───────────────────────────────────────────────
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive

# Estas libs não estão no AppImage porque a excludelist do formato as mantém de
# fora de propósito: são coisas que precisam casar com o hardware e o driver do
# host. A lista foi derivada rodando ldd em todos os ELF da árvore extraída, não
# por tentativa-e-erro — ver README, "Como a lista de libs foi derivada".
#
# Três libs que o ldd aponta ficaram de fora de propósito: libinput10, libmtdev1
# e libts0. Elas são exigidas só pelo platforms/libqlinuxfb.so, o backend de
# framebuffer/touchscreen do Qt, que nunca é carregado num desktop com X ou
# Wayland. A varredura do README continua acusando as três; é esperado.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      libgl1 libglu1-mesa libglx-mesa0 libegl1 \
      libxcb-cursor0 libxcb-icccm4 libxcb-keysyms1 libxcb-randr0 \
      libxcb-render-util0 libxcb-shape0 libxcb-xinerama0 \
      libxkbcommon-x11-0 libxkbfile1 libxtst6 libxss1 \
      libxdamage1 libxcomposite1 libxfixes3 libxrandr2 \
      libice6 libsm6 libfontconfig1 \
      libnss3 libasound2t64 libpulse0 libdbus-1-3 \
      libharfbuzz0b \
      libwayland-cursor0 libwayland-server0 \
      fonts-dejavu-core ca-certificates && \
    rm -rf /var/lib/apt/lists/*

COPY --from=extract /appdir /opt/pt

# O shim entra duas vezes de propósito: como pt-host-open para o $BROWSER que o
# wrapper exporta, e como xdg-open para ganhar do /usr/bin/xdg-open no PATH.
COPY pt-host-open /usr/local/bin/pt-host-open
COPY pt /usr/local/bin/pt
RUN chmod +x /usr/local/bin/pt-host-open /usr/local/bin/pt && \
    ln -s pt-host-open /usr/local/bin/xdg-open
