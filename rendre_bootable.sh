#!/usr/bin/env bash
# ============================================================
#  rendre_bootable.sh — analyse github-os, la rend démarrable, lance QEMU
#  Usage : bash rendre_bootable.sh [dossier contenant github-os-1.0.iso/.img]
# ============================================================
set -uo pipefail
SRC="${1:-$HOME/workspace-f5fb374a-165c-4837-9180-4b0eb7b70d7e/download}"
ISO="$SRC/github-os-1.0.iso"; IMG="$SRC/github-os-1.0.img"
WORK="$HOME/github-os-boot"; OUT="$WORK/github-os-1.0-boot.iso"
QEMU=(qemu-system-x86_64 -m 512 -net none)
[ -w /dev/kvm ] && QEMU+=(-enable-kvm)

# ---------- [1/5] Prérequis ----------
echo "[1/5] Prérequis système"
need=()
for p in xorriso:xorriso grub-mkrescue:grub-common mtools:mtools unzip:unzip file:file qemu-system-x86_64:qemu-system-x86; do
  command -v "${p%%:*}" >/dev/null || need+=("${p##*:}")
done
dpkg -s grub-pc-bin >/dev/null 2>&1 || need+=(grub-pc-bin)
dpkg -s grub-efi-amd64-bin >/dev/null 2>&1 || need+=(grub-efi-amd64-bin)
[ ${#need[@]} -gt 0 ] && sudo apt-get install -y "${need[@]}"
echo "  ✓ outils prêts"

# ---------- [2/5] Analyse des images ----------
echo "[2/5] Analyse"
[ -f "$ISO" ] || [ -f "$IMG" ] || { echo "  ✗ rien dans $SRC"; exit 1; }
if [ -f "$ISO" ]; then
  if xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null | grep -q 'El Torito boot img'; then
    echo "  ✓ l'ISO est déjà démarrable → lancement direct"; exec "${QEMU[@]}" -cdrom "$ISO" -boot d
  fi
  echo "  - ISO : données seulement, aucun secteur de démarrage (El Torito absent)"
fi
if [ -f "$IMG" ]; then
  SIG=$(dd if="$IMG" bs=1 skip=510 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')
  if [ "$SIG" = "55aa" ]; then
    echo "  ✓ l'IMG a une signature de démarrage 55AA → lancement en disque"
    exec "${QEMU[@]}" -drive file="$IMG",format=raw,if=ide -boot c
  fi
  echo "  - IMG : $(file -b "$IMG") — pas de secteur de démarrage"
fi

# ---------- [3/5] Extraction du contenu ----------
echo "[3/5] Extraction du contenu"
rm -rf "$WORK"; mkdir -p "$WORK/contenu" "$WORK/iso/boot/grub"
[ -f "$ISO" ] && xorriso -osirrox on -indev "$ISO" -extract / "$WORK/contenu/iso" >/dev/null 2>&1
[ -f "$IMG" ] && { mkdir -p "$WORK/contenu/img"; unzip -qo "$IMG" -d "$WORK/contenu/img" 2>/dev/null; true; }
chmod -R u+w "$WORK/contenu"
echo "  contenu trouvé :"
find "$WORK/contenu" -type f -printf '    %P  (%s o)\n' | head -40

# ---------- [4/5] Recherche du noyau + fabrication de l'ISO GRUB ----------
echo "[4/5] Recherche d'un noyau"
LINUX=""; MB=""; MBTYPE=""; INITRD=""
while IFS= read -r f; do
  t=$(file -b "$f")
  if [[ $t == *"Linux kernel x86 boot executable"* ]] && [ -z "$LINUX" ]; then LINUX="$f"
  elif [[ $t == ELF* ]] && [ -z "$MB" ]; then
    if   grub-file --is-x86-multiboot2 "$f" 2>/dev/null; then MB="$f"; MBTYPE=multiboot2
    elif grub-file --is-x86-multiboot  "$f" 2>/dev/null; then MB="$f"; MBTYPE=multiboot; fi
  fi
  case "$(basename "$f")" in initrd*|initramfs*|*.cpio|*.cpio.gz) [ -z "$INITRD" ] && INITRD="$f";; esac
done < <(find "$WORK/contenu" -type f)

CFG="$WORK/iso/boot/grub/grub.cfg"
if [ -n "$MB" ]; then
  echo "  ✓ noyau $MBTYPE : ${MB#$WORK/contenu/}"
  cp "$MB" "$WORK/iso/boot/kernel.elf"
  printf 'set timeout=1\nmenuentry "GITHUB OS" {\n  %s /boot/kernel.elf\n  boot\n}\n' "$MBTYPE" > "$CFG"
elif [ -n "$LINUX" ]; then
  echo "  ✓ noyau Linux : ${LINUX#$WORK/contenu/}"
  cp "$LINUX" "$WORK/iso/boot/vmlinuz"
  { echo 'set timeout=1'; echo 'menuentry "GITHUB OS (Linux)" {'
    echo '  linux /boot/vmlinuz console=ttyS0 console=tty0'
    [ -n "$INITRD" ] && { cp "$INITRD" "$WORK/iso/boot/initrd"; echo '  initrd /boot/initrd'; }
    echo '}'; } > "$CFG"
else
  echo "  ✗ AUCUN noyau démarrable dans ces images."
  echo "    L'ISO et l'IMG ne contiennent que des fichiers : il n'y a pas d'OS à démarrer."
  echo "    Il faut le code source ou le binaire du noyau (kernel.elf / vmlinuz)."
  exit 2
fi
grub-mkrescue -o "$OUT" "$WORK/iso" >/dev/null 2>&1 || { echo "  ✗ grub-mkrescue a échoué"; exit 1; }
xorriso -indev "$OUT" -report_el_torito plain 2>/dev/null | grep -q 'El Torito boot img' \
  && echo "  ✓ ISO démarrable BIOS + UEFI : $OUT" || { echo "  ✗ ISO produite sans secteur de démarrage"; exit 1; }

# ---------- [5/5] Lancement ----------
echo "[5/5] Lancement QEMU"
exec "${QEMU[@]}" -cdrom "$OUT" -boot d -serial stdio
