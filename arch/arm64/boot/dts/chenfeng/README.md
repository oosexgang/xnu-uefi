# Xiaomi 14 Civi (`chenfeng`)

| | |
| --- | --- |
| Device | Xiaomi 14 Civi (also sold as Civi 4 Pro; `ro.product.device` is `chenfeng`) |
| SoC | Snapdragon 8s Gen 3 (SM8635, cliffs); `soc.dtsi` |
| State | The UEFI (OpenDuet + loader) boots from RAM and answers adb; Darwin has not been started on it yet (2026-12-20) |

Nothing in the procedure writes to the phone's storage. It is started with `fastboot boot` and runs
from RAM; a reboot brings Android back. It needs an unlocked bootloader.

## State

Seen on the phone, 2026-12-20, with a TWRP-generated UEFI image (`fastboot boot`, no kernel):
the HackiOS logo, `adb shell info` (screen 1236 x 2750 at 0xe3940000), `adb shell log` showing the
DWC3 at 0xa600000 on the bus (55 USB steps, DSTS 0x960001) and a computer choosing it. That needed
the cliffs USB clocks (merged upstream in PR #8): the eUSB2 PHY's reference clock switch in the
pineapple TCSRCC must not be touched on this phone — reading 0x1f71118 hangs it until the watchdog
resets it, so it stays as the bootloader left it.

Not seen: any Darwin kernel boot, home screen, touch, buttons, GPU, sound, Wi-Fi, modem. No
feature is listed in `board.dts` yet. `adb shell partitions` in the UEFI said "none found" (the
UFS partition list was empty), so reading the phone's firmware through the UEFI is not yet known
to work on this phone.

| What | Feature / boot argument | State |
| --- | --- | --- |
| UEFI + adb over USB | none | seen working 2026-12-20 |
| Boot to the home screen | none | not tried |
| Touch, buttons, GPU, sound, camera, Wi-Fi, modem | | not tried |

`tools/boards.py status chenfeng` lists every feature with what it still needs.

## Where the values come from

`board.dts` and `soc.dtsi` were started by `tools/boards.py new chenfeng --soc sm8635 --dts` from
the phone's own Android device tree: panel node
`qcom,mdss_dsi_n9_42_02_0a_p2_dsc_cmd` (backlight numbers), PMK8550/PMXR2230 keys and RTC, torch,
mic codec reset, and the SoC block addresses (GCC, dispcc, DSI, TLMM, SPMI arbiter, apps SMMU,
TSENS, EPSS cpufreq, GIC, UFS). The framebuffer address is from the loader on the phone
(`adb shell info`). Guessed, and marked as such in `soc.dtsi`: the platform io window (the
Snapdragon 7-series ports' values) and the display clock offsets (gcc-cliffs.c's probe vote and
the pineapple dispcc's GDSC/AHB offsets; there is no dispcc-cliffs.c in Linux), which is why the
backlight is "soft" for the first run. The device tree itself is never committed.

## What a boot needs besides this package

The kernel from hackios-xnu-kernel built with this package's row, a system image made from the
user's own iPhone12,1 iOS 27.2 IPSW (`tools/ios/`), and the phone's firmware taken from the same
phone. RAM at 0xf0000000 is reserved on this phone (trust_ui_vm_region), so the loader payload
base is 0xd0000000, as the TWRP ZIP already generates. Somebody else with a chenfeng should be
able to reproduce the UEFI+adb state from the main branch alone; a Darwin boot is not yet claimed.

## Notes

- Do not touch the TCSR USB2 reference switch (0x1f40000 + 0x31118) on cliffs: it hangs the phone.
- `partitions: none found` in the UEFI needs investigating before `tools/ios/build.sh firmware`
  can read this phone's firmware through it.
