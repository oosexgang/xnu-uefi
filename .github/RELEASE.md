More phones to try it on, and one likely reason for "`OKAY`, and then nothing" out of the way. Flash a ZIP in TWRP and it builds a UEFI for the phone it is on.

**Start with `Darwin-OpenCore-TWRP.zip`.** It writes no partition: it leaves `UEFI-NAME.img` beside itself, and you start that with `fastboot boot UEFI-NAME.img`.

`Darwin-OpenCore-TWRP-install.zip` puts the UEFI in the recovery's place. It copies the partition first, but try the other one before it and read [TWRP.md](https://github.com/oosexgang/xnu-uefi/blob/main/boot/opencore/Docs/TWRP.md#in-the-recoverys-place).

### New

- **Stuck on the maker's logo after `fastboot boot`?** Where the phone's own boot image is of the newer kind (header 3 or 4), `Darwin-OpenCore-TWRP.zip` now leaves two images, `UEFI-NAME.img` and the same UEFI with the other header (`-header1` or `-header4` in its name). If the first one stays on the logo, try the second.
- Nothing Phone (3a): its chip (Snapdragon 7s Gen 3) and its screen are known, and it gets a header 4 image first.
- USB drivers for adb on the 8 Gen 2, 8s Gen 3, 8 Gen 3, 8 Elite and 7s Gen 3.
- The screen's size is read from the phone's device tree when the recovery does not say it.
- A damaged partition no longer takes the loader down, and older EROFS images are read right.

### Seen working

The UEFI has come up on a POCO X5 Pro (Snapdragon 778G) and on a phone with MediaTek's MT6762. adb was seen on the POCO X5 Pro and on a Xiaomi 14 Civi (8s Gen 3), iOS only on the POCO X5 Pro. Those runs were made before this release.

**Not seen on a phone yet:** the Nothing Phone (3a) fix, and adb on the 8 Gen 2, 8 Gen 3, 8 Elite and 7s Gen 3. If you have one of these, your report is what is missing.

### Good to know

- The ZIPs have the UEFI and the loader, **no kernel and no iOS**.
- These two ZIPs were put together by GitHub from this tag. `SHA256SUMS` has their checksums.
- Something went wrong? Open an issue with `REPORT.md` and a photo of the screen. Keep the `dump/` folder to yourself.

Everything that changed: [Changelog](https://github.com/oosexgang/xnu-uefi/blob/main/boot/opencore/Changelog.md).
