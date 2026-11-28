#!/bin/bash
# AstroArch x86: Secure Boot with shim + a Machine Owner Key (MOK).
#   secureboot.sh install-grub   UEFI GRUB (modules built in, SBAT) signed with the MOK, shim in front
#   secureboot.sh sign-kernel    sign /boot/vmlinuz-linux with the MOK
# /boot is the FAT32 partition shared by BIOS and UEFI. Does nothing when the key is absent
# (image built without Secure Boot).
set -eu

SB=/etc/astroarch/secureboot
KEY=$SB/MOK.key
CRT=$SB/MOK.crt
CER=$SB/MOK.cer
BOOT=/boot

# Everything GRUB needs is built in: under Secure Boot GRUB refuses to insmod modules
GRUB_MODULES="all_video boot configfile echo efifwsetup fat font gettext gzio halt linux ls normal part_gpt part_msdos reboot search search_fs_uuid test tpm loadenv"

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
            LC_ALL=C grub-mkimage -O x86_64-efi -o "$tmp/grubx64.efi" -p '(,msdos1)/grub' \
                --sbat "$tmp/sbat.csv" $GRUB_MODULES 2> "$tmp/mkimage.err"
        }
        gen=$SBAT_GRUB_MIN
        mkimage "$gen"
        lvl=$(sed -n 's/.*build-time Global SBAT level \([0-9][0-9]*\).*/\1/p' "$tmp/mkimage.err" | head -n1)
        if [ -n "$lvl" ] && [ "$lvl" -gt "$gen" ]; then
            gen=$lvl
            mkimage "$gen"
        fi
        cat "$tmp/mkimage.err" >&2
        install -d "$BOOT/EFI/BOOT"
        # shim starts "grubx64.efi" from its own directory and checks it against the MOK
        sbsign --key "$KEY" --cert "$CRT" --output "$BOOT/EFI/BOOT/grubx64.efi" "$tmp/grubx64.efi"
        install -m644 "$shim" "$BOOT/EFI/BOOT/BOOTX64.EFI"
        install -m644 "$mm" "$BOOT/EFI/BOOT/mmx64.efi"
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
