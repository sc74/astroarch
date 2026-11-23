#!/bin/bash
# Runs after an upgrade of the grub package (pacman hook): writes the new boot code to the disk
# of the root partition, so it matches the modules in /boot/grub.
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

# UEFI: /boot is the EFI System Partition. Removable path (EFI/BOOT/BOOTX64.EFI), so the disk
# boots in any PC it is moved to
if [ -d /sys/firmware/efi ] && mountpoint -q /boot; then
    grub-install --target=x86_64-efi --efi-directory=/boot --removable --no-nvram \
        || echo "astroarch: grub-install (UEFI) failed, boot code not updated" >&2
fi

# BIOS: only possible on an MBR disk (or a GPT one with a BIOS boot partition)
grub-install --target=i386-pc "$disk" 2>/dev/null \
    || echo "astroarch: grub-install (BIOS) skipped on $disk" >&2

exit 0
