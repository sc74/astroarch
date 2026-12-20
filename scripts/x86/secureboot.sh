#!/bin/bash
# AstroArch x86: Secure Boot with shim + a Machine Owner Key (MOK).
#   secureboot.sh install-grub   UEFI GRUB (modules built in, SBAT) signed with the MOK, shim in front
#   secureboot.sh sign-kernel    sign /boot/vmlinuz-linux with the MOK
# /boot is the FAT32 partition shared by BIOS and UEFI. Does nothing when the key is absent
# (image built without Secure Boot).
#
# The installed system (astroarch-installer) can differ from the image: GPT disk, GRUB in its own
# folder of an existing EFI System Partition (dual boot with Windows). It says so in
# /etc/astroarch/secureboot/install.conf (shell syntax), which is read when it exists:
#   SB_BOOT_UUID     file system UUID of /boot: GRUB finds it by UUID instead of (,msdos1)
#   SB_ESP_DIR       folder where shim and GRUB are written (default: $BOOT/EFI/BOOT)
#   SB_LOADER_NAME   file name of shim in that folder (default: BOOTX64.EFI)
# The image has no install.conf: nothing changes for it.
#
# The live ISO (scripts/iso/assemble_iso.sh of ArchLinux-x86-64) runs this script on the build host,
# through the environment (no install.conf there):
#   SB_DIR           folder of MOK.key / MOK.crt / MOK.cer (default /etc/astroarch/secureboot)
#   SB_BOOT_DIR      where MOK.cer is copied, and the kernel to sign is (default /boot)
#   SB_BOOT_LABEL    GRUB finds its files on the file system with this label (the ISO)
#   SB_GRUB_DIR      folder of grub.cfg on that file system (default /grub)
#   SB_EXTRA_MODULES more modules to build into GRUB (iso9660 search_label for the ISO)
set -eu

SB=${SB_DIR:-/etc/astroarch/secureboot}
KEY=$SB/MOK.key
CRT=$SB/MOK.crt
CER=$SB/MOK.cer
BOOT=${SB_BOOT_DIR:-/boot}
CONF=$SB/install.conf

# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"
SB_ESP_DIR=${SB_ESP_DIR:-$BOOT/EFI/BOOT}
SB_LOADER_NAME=${SB_LOADER_NAME:-BOOTX64.EFI}
SB_BOOT_UUID=${SB_BOOT_UUID:-}
SB_BOOT_LABEL=${SB_BOOT_LABEL:-}
SB_GRUB_DIR=${SB_GRUB_DIR:-/grub}
SB_EXTRA_MODULES=${SB_EXTRA_MODULES:-}

# Everything GRUB needs is built in: under Secure Boot GRUB refuses to insmod modules
GRUB_MODULES="all_video boot chain configfile echo efifwsetup fat font gettext gzio halt linux ls normal part_gpt part_msdos reboot search search_fs_uuid test tpm loadenv $SB_EXTRA_MODULES"

[ -f "$KEY" ] && [ -f "$CRT" ] || exit 0

case "${1:-}" in
    install-grub)
        shim=/usr/share/shim-signed/shimx64.efi
        mm=/usr/share/shim-signed/mmx64.efi
        sbat=/usr/share/grub/sbat.csv
        for f in "$shim" "$mm" "$sbat"; do
            [ -f "$f" ] || { echo "astroarch secureboot: $f is missing" >&2; exit 1; }
        done
        tmp=$(mktemp -d)
        # shim refuses a GRUB whose SBAT generation is below the one in its revocation policy, even when
        # the key is enrolled. The sbat.csv of the Arch package can declare an older generation than the
        # GRUB it ships ("grub,4" while the GRUB itself is generation 6): grub-mkimage reports its own
        # build-time level in a warning, and that level is used when it is higher. SBAT_GRUB_MIN (default 5)
        # is a floor for a shim whose policy asks for more than the GRUB declares
        SBAT_GRUB_MIN=${SBAT_GRUB_MIN:-5}
        mkimage() {   # $1 = SBAT generation of "grub"
            awk -F, -v min="$1" 'BEGIN { OFS = "," } $1 == "grub" && $2 + 0 < min + 0 { $2 = min } { print }' \
                "$sbat" > "$tmp/sbat.csv"
            if [ -n "$SB_BOOT_UUID" ] || [ -n "$SB_BOOT_LABEL" ]; then
                # The boot file system is found by its UUID (or its label, for the ISO), whatever the
                # partition table or the partition number
                if [ -n "$SB_BOOT_UUID" ]; then
                    printf 'search --no-floppy --fs-uuid --set=root %s\n' "$SB_BOOT_UUID" > "$tmp/early.cfg"
                else
                    printf 'search --no-floppy --label --set=root %s\n' "$SB_BOOT_LABEL" > "$tmp/early.cfg"
                fi
                printf 'set prefix=($root)%s\n' "$SB_GRUB_DIR" >> "$tmp/early.cfg"
                LC_ALL=C grub-mkimage -O x86_64-efi -o "$tmp/grubx64.efi" -p "$SB_GRUB_DIR" -c "$tmp/early.cfg" \
                    --sbat "$tmp/sbat.csv" $GRUB_MODULES 2> "$tmp/mkimage.err"
            else
                LC_ALL=C grub-mkimage -O x86_64-efi -o "$tmp/grubx64.efi" -p '(,msdos1)/grub' \
                    --sbat "$tmp/sbat.csv" $GRUB_MODULES 2> "$tmp/mkimage.err"
            fi
        }
        gen=$SBAT_GRUB_MIN
        mkimage "$gen"
        lvl=$(sed -n 's/.*build-time Global SBAT level \([0-9][0-9]*\).*/\1/p' "$tmp/mkimage.err" | head -n1)
        if [ -n "$lvl" ] && [ "$lvl" -gt "$gen" ]; then
            gen=$lvl
            mkimage "$gen"
        fi
        cat "$tmp/mkimage.err" >&2
        install -d "$SB_ESP_DIR"
        # shim starts "grubx64.efi" from its own directory and checks it against the MOK
        sbsign --key "$KEY" --cert "$CRT" --output "$SB_ESP_DIR/grubx64.efi" "$tmp/grubx64.efi"
        install -m644 "$shim" "$SB_ESP_DIR/$SB_LOADER_NAME"
        install -m644 "$mm" "$SB_ESP_DIR/mmx64.efi"
        # the certificate to enroll from MokManager ("Enroll key from disk")
        [ -f "$CER" ] && install -m644 "$CER" "$BOOT/MOK.cer"
        rm -rf "$tmp"
        ;;
    sign-kernel)
        k=$BOOT/vmlinuz-linux
        [ -f "$k" ] || exit 0
        sbverify --cert "$CRT" "$k" >/dev/null 2>&1 && exit 0
        sbsign --key "$KEY" --cert "$CRT" --output "$k.signed" "$k"
        mv -f "$k.signed" "$k"
        ;;
    *)
        echo "usage: $0 install-grub|sign-kernel" >&2
        exit 2
        ;;
esac
