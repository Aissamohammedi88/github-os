#!/usr/bin/env bash
# ============================================================
#  demarrer_github_os.sh — GitHub OS démarre DANS QEMU uniquement
#  Rien n'est compilé ni lancé sur Mint : Mint fournit seulement QEMU.
#  Dans la VM : vrai noyau Linux (Alpine) → Node → next build → Chromium plein écran
#  Usage : bash demarrer_github_os.sh [--ram 4096] [--reset-cache]
# ============================================================
set -euo pipefail
RAM=4096; RESET=0
while [ $# -gt 0 ]; do case "$1" in
  --ram) RAM="$2"; shift 2;; --reset-cache) RESET=1; shift;; *) echo "option inconnue $1"; exit 1;; esac; done
ISO_ORIG="$HOME/workspace-f5fb374a-165c-4837-9180-4b0eb7b70d7e/download/github-os-1.0.iso"
WORK="$HOME/github-os-qemu"
OUT_ISO="$WORK/github-os-1.0-bootable.iso"
CACHE="$WORK/cache.qcow2"

# ---------- [1/5] Prérequis (hôte : QEMU seulement) ----------
echo "[1/5] Prérequis hôte"
manque=(); for p in qemu-system-x86 qemu-utils xorriso curl; do dpkg -s "$p" >/dev/null 2>&1 || manque+=("$p"); done
[ ${#manque[@]} -gt 0 ] && sudo apt-get install -y "${manque[@]}"
echo "  ✓ $(qemu-system-x86_64 --version | head -n1)"

# ---------- [2/5] Sources GitHub OS (copiées telles quelles, pas compilées ici) ----------
echo "[2/5] Sources"
[ -f "$ISO_ORIG" ] || { echo "  ✗ $ISO_ORIG introuvable"; exit 1; }
mkdir -p "$WORK"; rm -rf "$WORK/src"; mkdir -p "$WORK/src"
xorriso -osirrox on -indev "$ISO_ORIG" -extract /source "$WORK/src" >/dev/null 2>&1
chmod -R u+w "$WORK/src"
[ -f "$WORK/src/package.json" ] || { echo "  ✗ package.json absent dans l'ISO"; exit 1; }
rm -rf "$WORK/src/node_modules" "$WORK/src/.next"
echo "  ✓ $(find "$WORK/src" -type f | wc -l) fichiers source"

# ---------- [3/5] Alpine Linux officiel (vérifié SHA-256) ----------
echo "[3/5] Alpine Linux"
cd "$WORK"
REL=https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/x86_64
ISO_NAME=$(curl -fsSL "$REL/latest-releases.yaml" | awk '/flavor: alpine-standard/{f=1} f&&/file:/{print $2; exit}')
[ -n "$ISO_NAME" ] || { echo "  ✗ latest-releases.yaml illisible"; exit 1; }
VER=$(echo "$ISO_NAME" | sed -E 's/alpine-standard-([0-9]+\.[0-9]+).*/v\1/')
[ -f "$ISO_NAME" ] || curl -fL -o "$ISO_NAME" "$REL/$ISO_NAME"
curl -fsSL "$REL/$ISO_NAME.sha256" | sha256sum -c - || { echo "  ✗ SHA-256 invalide"; rm -f "$ISO_NAME"; exit 1; }

# ---------- [4/5] ISO démarrable : Alpine + GitHub OS + démarrage auto ----------
echo "[4/5] Fabrication de l'ISO démarrable"
rm -rf ovl; mkdir -p ovl/etc/{apk,local.d,network,runlevels/{sysinit,boot,default,shutdown}}
echo "alpine-base" > ovl/etc/apk/world
echo "githubos" > ovl/etc/hostname
printf 'auto lo\niface lo inet loopback\nauto eth0\niface eth0 inet dhcp\n' > ovl/etc/network/interfaces
for s in devfs dmesg mdev hwdrivers modloop; do ln -s /etc/init.d/$s ovl/etc/runlevels/sysinit/$s; done
for s in modules hostname bootmisc syslog networking; do ln -s /etc/init.d/$s ovl/etc/runlevels/boot/$s; done
ln -s /etc/init.d/local ovl/etc/runlevels/default/local
for s in killprocs mount-ro savecache; do ln -s /etc/init.d/$s ovl/etc/runlevels/shutdown/$s; done
cat > ovl/etc/local.d/githubos.start <<LOC
#!/bin/sh
principal() {
  echo "== GitHub OS : préparation (journal : /var/log/githubos.log) =="
  # modules du noyau (af_packet = DHCP, virtio_gpu = écran) : fournis par modloop
  rc-service modloop start 2>/dev/null || true
  modprobe af_packet 2>/dev/null || true
  modprobe virtio_gpu 2>/dev/null || true
  i=0
  until wget -q --spider http://dl-cdn.alpinelinux.org/ 2>/dev/null; do
    i=\$((i+1)); [ \$i -gt 15 ] && { echo "!! pas de réseau dans la VM : arrêt (voir ip a)"; return 1; }
    echo "  attente réseau (\$i/15)"; ip link set eth0 up; udhcpc -i eth0 -n -q -t 3 >/dev/null 2>&1; sleep 2
  done
  echo "  ✓ réseau OK"
  printf '/media/cdrom/apks\nhttp://dl-cdn.alpinelinux.org/alpine/$VER/main\nhttp://dl-cdn.alpinelinux.org/alpine/$VER/community\n' > /etc/apk/repositories
  apk update
  apk add e2fsprogs
  # disque cache persistant : node_modules, build et paquets gardés entre deux démarrages
  blkid /dev/vda >/dev/null 2>&1 || mkfs.ext4 -F -L ghcache /dev/vda
  mkdir -p /cache && mount /dev/vda /cache
  mkdir -p /cache/apk && ln -sfn /cache/apk /etc/apk/cache
  apk add nodejs npm chromium xinit xf86-video-modesetting mesa-dri-gallium font-dejavu
  setup-xorg-base
  rc-service udev start 2>/dev/null || true
  rc-service udev-trigger start 2>/dev/null || true
  rc-service udev-settle start 2>/dev/null || true
  SRC=/media/cdrom/githubos-src
  if [ ! -f /cache/app/.built ] || ! cmp -s \$SRC/package.json /cache/app/package.json; then
    echo "== npm install + next build (1er démarrage, quelques minutes) =="
    rm -rf /cache/app && cp -r \$SRC /cache/app && cd /cache/app
    npm ci --no-audit --no-fund || npm install --no-audit --no-fund
    npx next build && touch .built
  fi
  cd /cache/app
  npx next start -H 127.0.0.1 -p 3000 &
  until wget -qO- http://127.0.0.1:3000 >/dev/null 2>&1; do sleep 2; done
  echo "== lancement de l'interface =="
  B=\$(command -v chromium || command -v chromium-browser)
  xinit "\$B" --no-sandbox --kiosk --no-first-run --disable-gpu http://127.0.0.1:3000 -- :0 vt1 -nolisten tcp
}
principal 2>&1 | tee /var/log/githubos.log > /dev/console &
LOC
chmod +x ovl/etc/local.d/githubos.start
tar -czf githubos.apkovl.tar.gz -C ovl etc
rm -f "$OUT_ISO"
xorriso -indev "$ISO_NAME" -outdev "$OUT_ISO" \
  -map githubos.apkovl.tar.gz /githubos.apkovl.tar.gz \
  -map "$WORK/src" /githubos-src \
  -boot_image any replay >/dev/null 2>&1
xorriso -indev "$OUT_ISO" -report_el_torito plain 2>/dev/null | grep -q 'El Torito boot img' \
  || { echo "  ✗ ISO non démarrable"; exit 1; }
echo "  ✓ $OUT_ISO ($(du -h "$OUT_ISO" | cut -f1)) — démarrable BIOS + UEFI"
[ "$RESET" = 1 ] && rm -f "$CACHE"
[ -f "$CACHE" ] || qemu-img create -f qcow2 "$CACHE" 8G >/dev/null
echo "  ✓ disque cache : $CACHE"

echo "  ✓ modloop activé (modules noyau + réseau DHCP)"

# ---------- [5/5] Démarrage QEMU ----------
echo "[5/5] Démarrage QEMU — 1er démarrage 5-10 min (téléchargements + build), ensuite ~1 min"
ACC=(); [ -w /dev/kvm ] && ACC=(-enable-kvm -cpu host) || echo "  ! sans KVM ce sera lent : sudo usermod -aG kvm \$USER puis reconnexion"
exec qemu-system-x86_64 "${ACC[@]}" -m "$RAM" -smp 2 -vga virtio \
  -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
  -drive file="$CACHE",if=virtio,format=qcow2 \
  -usb -device usb-tablet -cdrom "$OUT_ISO" -boot d
