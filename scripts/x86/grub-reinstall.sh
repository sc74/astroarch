#!/bin/bash
# Runs after an upgrade of the grub (or shim-signed-bin) package (pacman hook): writes the new boot
# code to the disk of the root partition, so it matches the modules in /boot/grub.
# grub.cfg is static (/boot/vmlinuz-linux and /boot/initramfs-linux.img keep their names across
# kernel upgrades), it is not touched here. /boot is a FAT32 partition shared by BIOS and UEFI.
# This script never fails the pacman transaction.

root_src=$(readlink -f "$(findmnt -no SOURCE /)")
case "$root_src" in
    /dev/*) ;;
    *) exit 0 ;;
esac

parent=$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n1)
[ -n "$parent" ] || exit 0
disk=/dev/$parent

if [ -f /etc/astroarch/secureboot/MOK.key ]; then
    # Secure Boot: shim + GRUB signed with the MOK (not the plain removable GRUB). Where they go
    # (removable path of /boot, or a folder of the ESP after a dual boot install) is in
    # /etc/astroarch/secureboot/install.conf, read by secureboot.sh
    /usr/lib/astroarch/secureboot.sh install-grub \
        || echo "astroarch: Secure Boot GRUB not updated" >&2
elif [ -d /sys/firmware/efi ] && mountpoint -q /efi; then
    # Dual boot install: GRUB lives in its own folder of the ESP of the other system, /boot is a
    # separate partition. The fallback path of the ESP (Windows') is not written
    grub-install --target=x86_64-efi --efi-directory=/efi --boot-directory=/boot --bootloader-id=AstroArch \
        || echo "astroarch: grub-install (UEFI, dual boot) failed, boot code not updated" >&2
elif [ -d /sys/firmware/efi ] && mountpoint -q /boot; then
    # UEFI: /boot is the EFI System Partition. Removable path (EFI/BOOT/BOOTX64.EFI), so the disk
    # boots in any PC it is moved to
    grub-install --target=x86_64-efi --efi-directory=/boot --removable --no-nvram \
        || echo "astroarch: grub-install (UEFI) failed, boot code not updated" >&2
fi

# BIOS: only possible on an MBR disk (or a GPT one with a BIOS boot partition)
grub-install --target=i386-pc "$disk" 2>/dev/null \
    || echo "astroarch: grub-install (BIOS) skipped on $disk" >&2

exit 0
