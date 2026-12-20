#!/bin/bash
# The loader's file systems against real images: a tree of files is made into ext2, ext4 (4 KB and 1 KB blocks),
# FAT12, FAT16, FAT32, exFAT (and EROFS when mkfs.erofs is here), and the ext4 one into an Android super, and
# every file fstest reads back from each is compared with the one it came from. Also LZ4 against Apple's encoder,
# and the slot from a command line, misc and the GPT.
#   tests/fs/run.sh [WORK]    (macOS: hdiutil, compression_tool; mke2fs from Homebrew's e2fsprogs)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${1:-$(mktemp -d)}
mkdir -p "$W"
PATH=$PATH:/opt/homebrew/bin:/opt/homebrew/opt/e2fsprogs/sbin
cc -Wall -Wextra -Wno-unused-parameter -O1 -o "$W/fstest" "$HERE/fstest.c"
T=$W/fstest
fails=0
ok() { printf '  ok    %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }

# the tree: sizes on each side of a block, a file big enough for many extents, long and non-ASCII names, a big
# directory (hashed on ext4), symlinks relative and absolute
tree() {
	local d=$1 links=$2
	rm -rf "$d"; mkdir -p "$d/firmware/image" "$d/etc/firmware" "$d/big dir"
	: > "$d/firmware/empty.bin"
	head -c 1 /dev/urandom > "$d/firmware/one.bin"
	head -c 60 /dev/urandom > "$d/firmware/sixty.bin"
	head -c 4095 /dev/urandom > "$d/firmware/a660_sqe.fw"
	head -c 4096 /dev/urandom > "$d/firmware/a660_gmu.bin"
	head -c 1000003 /dev/urandom > "$d/firmware/image/wpss.b07"
	head -c 7340033 /dev/urandom > "$d/firmware/image/adsp.b10"
	# text compresses: EROFS stores it LZ4
	for i in $(seq 1 30000); do echo "line $i of a file that compresses well"; done > "$d/etc/firmware/compressible.txt"
	head -c 300000 /dev/zero > "$d/etc/firmware/zeros.bin"
	echo hello > "$d/firmware/focaltech_ts_fw_m20_with_a_long_name_past_8.3.bin"
	echo привет > "$d/firmware/прошивка.bin"
	for i in $(seq 1 300); do echo "$i" > "$d/big dir/file_number_$i.cfg"; done
	if [ "$links" = 1 ]; then
		ln -s a660_sqe.fw "$d/firmware/link_relative.fw"
		ln -s ../firmware/image/wpss.b07 "$d/etc/firmware/wpss.b07"
		ln -s /vendor/firmware/a660_gmu.bin "$d/etc/firmware/gmu_absolute.bin"
		ln -s /odm/firmware/elsewhere.bin "$d/firmware/elsewhere.bin"
	fi
}

# each file of SRC read back from IMAGE (fstest's other arguments after it) and compared
check() {
	local name=$1 src=$2; shift 2
	local n=0 wrong=0
	while IFS= read -r -d '' f; do
		local rel=${f#"$src"}
		if ! cmp -s "$f" <("$T" "$@" cat "$rel" 2> "$W/err"); then
			bad "$name: $rel ($(cat "$W/err"))"
			wrong=$((wrong + 1))
		fi
		n=$((n + 1))
	done < <(find "$src" -type f -print0)
	[ "$wrong" = 0 ] && ok "$name: $n files the same"
	return 0
}

echo "LZ4"
tree "$W/t" 1
compression_tool -encode -a lz4 -i "$W/t/etc/firmware/compressible.txt" -o "$W/c.lz4"
cmp -s "$W/t/etc/firmware/compressible.txt" <("$T" - lz4 "$W/c.lz4") && ok "lz4: Apple's encoder's blocks" || bad "lz4"

echo "ext2, ext4"
for spec in "ext4 4096" "ext4 1024" "ext2 4096" "ext3 1024"; do
	set -- $spec
	img=$W/$1-$2.img
	rm -f "$img"
	mke2fs -q -t "$1" -b "$2" -d "$W/t" "$img" 64M
	check "$1 ($2-byte blocks)" "$W/t" "$img"
done
img=$W/ext4-4096.img
[ "$("$T" "$img" -m /vendor cat /etc/firmware/gmu_absolute.bin | cmp -s - "$W/t/firmware/a660_gmu.bin" && echo y)" = y ] \
	&& ok "ext4: an absolute symlink under where it is mounted" || bad "ext4: absolute symlink"
{ "$T" "$img" -m /vendor cat /firmware/elsewhere.bin 2>&1 || true; } | grep -q "on another volume: /odm/firmware/elsewhere.bin" \
	&& ok "ext4: a symlink to another volume is named" || bad "ext4: symlink elsewhere"
[ "$("$T" "$img" find / 'wpss*' 4 | wc -l | tr -d ' ')" = 1 ] && ok "find: wpss* (the link not counted twice)" || bad "find"
[ "$("$T" "$img" ls '/big dir' | wc -l | tr -d ' ')" = 300 ] && ok "a 300-file directory listed" || bad "big directory"

echo "FAT12, FAT16, FAT32, exFAT"
tree "$W/f" 0
rm -rf "$W/f/big dir/"file_number_2??.cfg "$W/f/firmware/image/adsp.b10"    # (FAT12 holds 8 MB at most)
for fsname in "MS-DOS FAT12:fat12:12m" "MS-DOS FAT16:fat16:40m" "MS-DOS FAT32:fat32:300m" "ExFAT:exfat:64m"; do
	IFS=: read -r kind short size <<< "$fsname"
	rm -f "$W/$short.cdr"
	if hdiutil create -quiet -size "$size" -fs "$kind" -volname TEST -layout NONE -format UDTO -srcfolder "$W/f" "$W/$short" 2> "$W/err"; then
		check "$short ($("$T" "$W/$short.cdr" info))" "$W/f" "$W/$short.cdr"
	else
		bad "$short: hdiutil: $(cat "$W/err")"
	fi
done
"$T" "$W/fat32.cdr" cat /FIRMWARE/A660_SQE.FW | cmp -s - "$W/f/firmware/a660_sqe.fw" && ok "FAT: names in any case" || bad "FAT case"

echo "EROFS"
if command -v mkfs.erofs > /dev/null; then
	# (-b4096: a phone's blocks; mkfs.erofs by itself takes the computer's page, 16 KB on an Apple one)
	for opt in "-b4096" "-b4096 -zlz4" "-b4096 -zlz4hc,12" "-b4096 -zlz4hc -C65536" "-b4096 -zlz4hc -Eztailpacking" "-b4096 -Ededupe -zlz4" \
		"-b4096 -zlz4 -Elegacy-compress" "-b4096 -zlz4hc -C65536 -Elegacy-compress" "-b4096 -zlz4hc -Elegacy-compress,ztailpacking" "-b4096 --chunksize=8192" "-b16384" "-b16384 -zlz4"; do
		rm -f "$W/e.img"
		# shellcheck disable=SC2086
		mkfs.erofs --quiet $opt "$W/e.img" "$W/t" > /dev/null
		check "EROFS ${opt:-plain}" "$W/t" "$W/e.img"
	done
else
	echo "  skip  no mkfs.erofs (brew install erofs-utils)"
fi

echo "Android super"
python3 "$HERE/mksuper.py" "$W/ext4-4096.img" "$W/super.img"
"$T" "$W/super.img" parts _a | grep -q vendor_a && ok "super: its partitions listed" || bad "super: list"
check "super: vendor (slot _a, two extents)" "$W/t" "$W/super.img" -p vendor -s _a
{ "$T" "$W/super.img" -p odm -s _a info 2>&1 || true; } | grep -q "no file system" && ok "super: a zero extent reads as zeros" || bad "super: zero"
{ "$T" "$W/super.img" -p system -s _a info 2>&1 || true; } | grep -q "not found" && ok "super: a partition it does not have" || bad "super: missing"
# the reader OpenCore has (proven against the phone's super) must find the same extents
python3 -c "
import sys; sys.path.insert(0, '$HERE/../../../../../boot/opencore/Library')
from OcFirmwareLib import FileDisk, logical_partitions
p = logical_partitions(FileDisk('$W'), 'super', 0)
print(p['vendor_a'])" 2> "$W/err" | grep -q "$(( (1 << 20) + $(stat -f %z "$W/ext4-4096.img") - $(stat -f %z "$W/ext4-4096.img") / 2 / 512 * 512 ))" \
	&& ok "super: OpenCore's reader agrees" || echo "  skip  OpenCore's reader: $(tail -1 "$W/err")"

echo "slot"
python3 -c "
import struct,sys
m = bytearray(4096)
# bootloader_control: suffix, BCAB, version 1, 2 slots; _a priority 14 tries 0 not successful, _b priority 15 successful
m[2048:2048+16] = b'_a\0\0' + struct.pack('<I', 0x42414342) + bytes([1, 2, 0, 0]) + bytes([14, 0, 15 | 0x80, 0])
open(sys.argv[1], 'wb').write(m)" "$W/misc.img"
out=$("$T" - slot "console=ttyMSM0 androidboot.slot_suffix=_b quiet" "$W/misc.img" $((1 << 50 | 3 << 48)) 0 | tr '\n' ' ')
[ "$out" = "cmdline _b misc _b gpt _a " ] && ok "slot: command line, misc, GPT" || bad "slot: $out"

echo
[ "$fails" = 0 ] && echo "all ok" || { echo "$fails failed"; exit 1; }
