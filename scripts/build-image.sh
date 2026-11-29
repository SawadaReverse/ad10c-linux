#!/bin/sh
# Build a boot image (Android v0 header, Rockchip legacy flavour) that the
# AD10C vendor U-Boot accepts in the eMMC "boot" or "recovery" partition.
#
# usage: sh build-image.sh STOCK_RECOVERY_DIR OUT.img
#
# Environment:
#   LINUX_SRC  Linux source tree with kernel/patches applied   (required)
#   ZIMAGE     zImage to use        (default: $LINUX_OUT/arch/arm/boot/zImage)
#   LINUX_OUT  kernel build dir     (default: $LINUX_SRC)
#   DTS        device tree source   (default: ../dts/rk3288-ad10c.dts)
#
# STOCK_RECOVERY_DIR is your own stock recovery.img unpacked with
#   python3 bootimg.py unpack recovery.img STOCK_RECOVERY_DIR
# Only its header.txt and "second" (the vendor resource image) are reused.
set -eu
[ $# -eq 2 ] || { sed -n '5p' "$0"; exit 2; }
STOCK=$1
OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
: "${LINUX_SRC:?set LINUX_SRC to the patched Linux source tree}"
LINUX_OUT=${LINUX_OUT:-$LINUX_SRC}
ZIMAGE=${ZIMAGE:-$LINUX_OUT/arch/arm/boot/zImage}
DTS=${DTS:-$HERE/../dts/rk3288-ad10c.dts}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Device tree (appended to the zImage; the vendor U-Boot FDT is ignored).
cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
	-I "$LINUX_SRC/include" -I "$LINUX_SRC/arch/arm/boot/dts/rockchip" \
	-I "$LINUX_SRC/scripts/dtc/include-prefixes" \
	"$DTS" -o "$WORK/ad10c.pre.dts"
dtc -q -I dts -O dtb -o "$WORK/rk3288-ad10c.dtb" "$WORK/ad10c.pre.dts"

S=$WORK/img
mkdir -p "$S"
cat "$ZIMAGE" "$WORK/rk3288-ad10c.dtb" > "$S/kernel"
# Trailer-only initramfs: the kernel finds no /init and mounts root= instead.
# (With an appended DTB the initrd location is not passed, so a real
# initramfs cannot be used.)
(cd "$S" && : | cpio -o -H newc --quiet | gzip -9 > ramdisk)
cp "$STOCK/second" "$S/second"
# U-Boot hashes each part with the RK3288 crypto engine; parts whose sizes
# are not 8-byte multiples are rejected (it drops to rockusb). Zero-pad to 512.
for p in kernel ramdisk; do
	sz=$(stat -c%s "$S/$p")
	pad=$(( (512 - sz % 512) % 512 ))
	[ "$pad" -gt 0 ] && head -c "$pad" /dev/zero >> "$S/$p"
done
# Keep the stock header but move "second" out of the kernel's way: U-Boot
# loads kernel@kernel_addr then second@second_addr, so a kernel longer than
# second_addr - kernel_addr gets its tail overwritten.
sed 's/^second_addr=.*/second_addr=0x61800000/' "$STOCK/header.txt" > "$S/header.txt"
ksz=$(stat -c%s "$S/kernel")
[ "$ksz" -lt $((0x61800000 - 0x60408000)) ] || { echo "kernel too big: $ksz"; exit 1; }
rm -f "$OUT"
python3 -I "$HERE/bootimg.py" pack "$S" "$OUT"
sz=$(stat -c%s "$OUT")
[ "$sz" -le 33554432 ] || { echo "image too big for the 32 MiB partition: $sz"; exit 1; }
echo "wrote $OUT ($sz bytes, md5 $(md5sum < "$OUT" | cut -d' ' -f1))"
