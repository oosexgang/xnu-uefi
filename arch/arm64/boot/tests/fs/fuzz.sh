#!/bin/bash
# The loader's file systems against damaged images (fsfuzz.c): small images of every kind run.sh makes, each spoilt and
# read ROUNDS times. Nothing may be read or written outside its memory, nothing may go on without an end, and what is
# read may not depend on what fresh memory held. About a minute with the 5000 rounds it has by itself.
#   tests/fs/fuzz.sh [WORK] [ROUNDS] [SEED]      (macOS: hdiutil; mke2fs and mkfs.erofs from Homebrew)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
W=${1:-$(mktemp -d)} ROUNDS=${2:-5000} SEED=${3:-1}
mkdir -p "$W/fi"
PATH=$PATH:/opt/homebrew/bin:/opt/homebrew/opt/e2fsprogs/sbin
JOBS=$(($(getconf _NPROCESSORS_ONLN) * 3 / 4)); [ "$JOBS" -gt 0 ] || JOBS=1

cc -Wall -Wextra -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all -o "$W/fsfuzz" "$HERE/fsfuzz.c"
cc -w -O1 -ftrivial-auto-var-init=pattern -DFILL=0xa5 -o "$W/fsfuzz-a" "$HERE/fsfuzz.c"
cc -w -O1 -ftrivial-auto-var-init=zero -DFILL=0 -o "$W/fsfuzz-0" "$HERE/fsfuzz.c"

# a small tree: what the loader looks for, sizes about a block's, files that compress and that do not, links
t=$W/ft
if [ ! -f "$W/fi/done" ]; then
	rm -rf "$t" "$W/fi"; mkdir -p "$W/fi" "$t/firmware/image" "$t/etc/firmware" "$t/big dir"
	head -c 1 /dev/urandom > "$t/firmware/one.bin"
	head -c 60 /dev/urandom > "$t/firmware/sixty.bin"
	head -c 4095 /dev/urandom > "$t/firmware/a660_sqe.fw"
	head -c 4096 /dev/urandom > "$t/firmware/a660_gmu.bin"
	head -c 300003 /dev/urandom > "$t/firmware/image/wpss.b07"
	for i in $(seq 1 9000); do echo "line $i of a file that compresses well"; done > "$t/etc/firmware/compressible.txt"
	head -c 100000 /dev/zero > "$t/etc/firmware/zeros.bin"
	echo hello > "$t/firmware/focaltech_ts_fw_m20_with_a_long_name_past_8.3.bin"
	echo привет > "$t/firmware/прошивка.bin"
	for i in $(seq 1 60); do echo "$i" > "$t/big dir/file_number_$i.cfg"; done
	for spec in "MS-DOS FAT12:fat12:4m" "MS-DOS FAT16:fat16:20m" "MS-DOS FAT32:fat32:40m" "ExFAT:exfat:8m"; do
		IFS=: read -r kind short size <<< "$spec"
		hdiutil create -quiet -size "$size" -fs "$kind" -volname TEST -layout NONE -format UDTO -srcfolder "$t" "$W/fi/$short" ||
			{ echo "  FAIL  $short: not made"; exit 1; }
	done
	ln -s a660_sqe.fw "$t/firmware/link_relative.fw"
	ln -s ../../firmware/image/wpss.b07 "$t/etc/firmware/wpss.b07"
	ln -s /vendor/firmware/a660_gmu.bin "$t/etc/firmware/gmu_absolute.bin"
	for spec in "ext4:1024:" "ext4:4096:" "ext4:4096:-O inline_data -I 256" "ext2:1024:"; do
		IFS=: read -r kind block opt <<< "$spec"
		# shellcheck disable=SC2086
		mke2fs -q -t "$kind" -b "$block" $opt -d "$t" "$W/fi/$kind-$block${opt:+-inline}.img" 8M
	done
	python3 "$HERE/mksuper.py" "$W/fi/ext4-4096.img" "$W/fi/super.img"
	n=0
	# (-b4096: a phone's; mkfs.erofs takes the computer's page, 16 KB on an Apple one)
	for opt in "-b4096" "-b4096 -zlz4" "-b4096 -zlz4 -Elegacy-compress" "-b4096 -zlz4hc -C65536" "-b4096 -zlz4hc -Eztailpacking" \
		"-b4096 -Ededupe -zlz4" "-b4096 --chunksize=8192" "-b4096 -zlz4 -Elegacy-compress -C16384" "-b16384 -zlz4"; do
		# shellcheck disable=SC2086
		mkfs.erofs --quiet $opt "$W/fi/erofs-$n.img" "$t" > /dev/null
		n=$((n + 1))
	done
	touch "$W/fi/done"
fi

# one image: the sanitizers' build, and the two whose sums must agree
one() {
	local img=$1 rounds=$2 mode=${3:-} n; n=$(basename "$img")
	if ! "$W/fsfuzz" "$img" "$rounds" "$SEED" $mode > "$W/$n.out" 2>&1; then
		echo "  FAIL  $n: $(grep -m1 "^fsfuzz: \(no end\|stopped\|more\|the\)" "$W/$n.out") ($(grep -m1 -o "runtime error.*\|ERROR: Addr.*" "$W/$n.out" | cut -c1-120)) $W/$n.out"
		return
	fi
	FSFUZZ_LOG="$W/$n.a" "$W/fsfuzz-a" "$img" "$rounds" "$SEED" $mode > /dev/null 2>&1 || true
	FSFUZZ_LOG="$W/$n.0" "$W/fsfuzz-0" "$img" "$rounds" "$SEED" $mode > /dev/null 2>&1 || true
	if ! cmp -s "$W/$n.a" "$W/$n.0"; then
		echo "  FAIL  $n: what nobody had written was used: round $(diff "$W/$n.a" "$W/$n.0" | sed -n '2s/^< \([0-9]*\).*/\1/p')"
		return
	fi
	echo "  ok    $n: $(tail -1 "$W/$n.out" | sed 's/^fsfuzz: //')"
}
export -f one; export W SEED
{
	echo "- $((ROUNDS * 20)) lz4"
	for img in "$W"/fi/*.img "$W"/fi/*.cdr; do
		case $img in */super.img) echo "$img $ROUNDS super" ;; *) echo "$img $ROUNDS" ;; esac
	done
} | xargs -P "$JOBS" -L 1 bash -c 'one "$@"' _ | tee "$W/results"
grep -q FAIL "$W/results" && exit 1
echo "all ok"
