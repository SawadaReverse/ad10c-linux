# Mainline Linux on the AD10C RK3288 tablet

Kernel patches, device tree and image tooling to run mainline Linux 7.3.3
with Debian 13 (trixie, armhf) on the "AD10C" wall-powered RK3288 tablet.
The vendor loader and U-Boot on the eMMC are left untouched; only the
Android `boot` and/or `recovery` partition is replaced, and the root file
system lives on the SD card.

## Hardware

| Part | Detail |
|---|---|
| SoC | Rockchip RK3288W, 2 GB DDR3, 8 GB eMMC |
| Vendor software | Android 5.1.1 `rk3288_box` (Firefly-RK3288 SDK based), root via `adb shell su` |
| Display | 800x1280 4-lane MIPI-DSI panel (pre-programmed controller) |
| Touch | Goodix GT9271 |
| Wi-Fi/BT | AP6212 (BCM43430A1) on SDIO |
| Audio | Everest ES8323 (speaker amp on GPIO7_B7, jack amp on GPIO8_B0, both on Output 2) |
| PMIC | ACT8846; CPU and GPU rails are EUP3265 bucks (register compatible with TCS4525) |
| RTC | HYM8563 |
| Keys | up/down/left/right/enter and a rear "back" key on a SARADC ch1 resistor ladder |
| Power | No battery; wall power (also powers up from USB alone) |

## Status

Works:

- Display (panel driver in this repo), touch, backlight
- CPU DVFS 312-1512 MHz (vendor PVTM table; throttles at about 70 C)
- GPU: panfrost (Mali-T760), 198-400 MHz
- Wi-Fi (brcmfmac), RTC, USB device mode (gadget Ethernet), USB host (second port)
- Audio: ES8323 to the 3.5 mm jack and the speaker
- Hardware H.264 decoding (hantro)
- Body keys as `adc-keys` (ADC values measured; they match the vendor table)
- Reboot straight into Linux: `systemctl reboot --reboot-argument=recovery`

Known limitations:

- The GPU is pinned to at most 400 MHz. The active VSEL register of the
  vdd_gpu buck is not verified.
- Bluetooth (AP6212 over UART, hci_bcm) is not set up.
- System suspend has not been looked at (the device is wall powered).
- One unexplained complete freeze has been seen.
- H.264 frames decoded by hantro (YUYV through the post-processor) show a
  small green strip in the bottom-left corner; not investigated.

## Repository layout

```
kernel/patches/   patches against Linux v7.3.3 (apply with git am or git apply)
kernel/config-7.3.3-ad10c
dts/rk3288-ad10c.dts
scripts/bootimg.py      unpack/pack the vendor boot image format
scripts/build-image.sh  zImage + DTB -> boot image the vendor U-Boot accepts
scripts/try-recovery.sh first test: write the recovery partition from Android and boot it once
rootfs/                 board-specific user-space settings (see below)
```

## Kernel

1. Check out Linux `v7.3.3` and apply `kernel/patches/*.patch`.
   - 0001: the real cause of the black screen. Mainline dw-mipi-dsi rounds the
     horizontal line timing up; in burst mode on this board the DSI line then
     becomes longer than the pixel line and nothing is shown.
   - 0002: `rockchipdrm.dsi_lane_mbps=` parameter (900 Mbps like the vendor BSP).
   - 0003: ES8323 needs two registers set, otherwise the DAC is silent on a
     cold boot.
   - 0004: the panel driver.
2. Copy `kernel/config-7.3.3-ad10c` to `.config`. The Wi-Fi firmware is built
   into the kernel (`CONFIG_EXTRA_FIRMWARE`), so point
   `CONFIG_EXTRA_FIRMWARE_DIR` to a directory with these **uncompressed** files
   from [linux-firmware](https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git),
   unchanged:
   - `brcm/brcmfmac43430-sdio.bin`
   - `brcm/brcmfmac43430-sdio.clm_blob`
   - `brcm/brcmfmac43430-sdio.txt` (a copy of `brcmfmac43430-sdio.AP6212.txt`)
3. `make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- olddefconfig zImage modules`

## Boot image

The vendor U-Boot only boots Android-format images, with quirks:

- The header `id` is `SHA1(kernel, len, ramdisk, len, second, len, hdr[32:576])`,
  plus a SHA256 of the same data at offset 0x270 (with 0x100 at 0x26c).
  `bootimg.py` reproduces the stock images byte for byte.
- Every part length must be a multiple of 8 bytes, otherwise U-Boot falls back
  to rockusb. The script pads to 512.
- The kernel is always loaded at 0x02000000; header addresses are ignored.
- The DTB is appended to the zImage. With an appended DTB the initrd location
  is not passed, so no initramfs can be used; root is mounted directly.

The image reuses the vendor resource image ("second") from your own stock
recovery partition. Dump it first (see Installation), then:

```
python3 scripts/bootimg.py unpack recovery.img stock-recovery/
LINUX_SRC=/path/to/linux sh scripts/build-image.sh stock-recovery/ linux.img
```

## Root file system

Create a Debian trixie armhf root with `debootstrap` (or `mmdebstrap`) and
copy it to the first partition of an SD card (ext4). The kernel command line
in the DTS uses `root=/dev/mmcblk1p1`. Add `/etc/fstab`, a user, and
`systemd-networkd` settings as you like. Install modules under
`/usr/lib/modules/` (do not untar an archive with a `lib/` root over `/`:
on merged-usr systems that replaces the `/lib` symlink and breaks the system).

USB gadget Ethernet is built in. The DTS fixes the MAC addresses
(tablet `02:ad:10:c0:00:02`, host `02:ad:10:c0:00:01`) so the host side can be
matched by MAC.

Board-specific settings that every user space needs (in `rootfs/`):

- `etc/udev/rules.d/99-goodix-calibration.rules`: corrects the touch panel's
  own stretch. Without it the touch point is off. Calibrated for landscape use
  with the output rotated (sway `transform 90`).
- `home-config/wireplumber/wireplumber.conf.d/50-ad10c-no-hw-mixer.conf`
  (copy to `~/.config/wireplumber/wireplumber.conf.d/`): stops WirePlumber's
  ACP probing from switching the speaker back on. Set the mixer once with
  `alsamixer` (PCM and Output 2 at 0 dB; Speaker or Headphone switch as you
  like) and save it with `alsactl store`.
- `home-config/wireplumber/wireplumber.conf.d/51-ad10c-no-suspend.conf`:
  keeps the ALSA sink open. When it is suspended and resumed, the jack
  amplifier sometimes stays silent.

Wi-Fi: set the regulatory domain for your country (`iw reg set XX`, and
`country=XX` in wpa_supplicant). Channels 12/13 are invisible with the
default world domain.

## Installation

Back up first. With `adb shell su` you can read every partition from
Android. Keep a full eMMC image and at least the stock `boot` and
`recovery` partitions.

Partitions (physical LBA = parameter offset + 0x2000):

| Partition | Physical sector |
|---|---|
| boot | 0x18000 |
| recovery | 0x28000 |

1. **First test (Android stays the default).** From a PC with `adb`:
   `sh scripts/try-recovery.sh linux.img` writes the image to the recovery
   partition through Android root, verifies it, and runs `adb reboot recovery`.
   The recovery request is one-shot (a register, not the misc partition), so a
   power cycle returns to Android. The script needs `adb`, and
   `rkdeveloptool` to detect a U-Boot rejection (rockusb).
2. **Boot Linux by default.** From Linux on the tablet, write the same image
   to the boot partition as well:
   `dd if=linux.img of=/dev/mmcblk0 bs=512 seek=$((0x18000)) conv=fsync`
   and read it back to compare. After that, power-on boots Linux.
3. **Return to Android.** Write your saved stock `boot` partition back to
   sector 0x18000 (and the stock `recovery` to 0x28000 if you want the stock
   recovery back).

Do not erase the eMMC loader (IDB) to boot from SD instead: the rkbin
maskrom loader did not start on this board, so a bricked eMMC may not be
recoverable over USB.

## License

Everything in this repository is licensed under the GNU General Public
License, version 2 (see `LICENSE`), and comes with no warranty.
