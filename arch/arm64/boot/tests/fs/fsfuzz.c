/*
 * The loader's file systems (src/volume.h) against damaged images: an image is held in memory, a few of its numbers are
 * spoilt, everything on it is read as the loader reads it, and what was spoilt is put back for the next round. The
 * reader may say FS_BAD or give a wrong file; it may not touch memory that is not its own, nor go on without an end.
 *
 *   fsfuzz IMAGE ROUNDS SEED [super]      (super: the image is Android's super, its logical partitions looked for too)
 *   fsfuzz - ROUNDS SEED lz4              LZ4 blocks, made up and spoilt
 *   FSFUZZ_ROUND=N fsfuzz ...             that one round alone, and what it spoils; FSFUZZ_FROM=N: from there on
 *
 * Built with the address and undefined behaviour sanitizers (fuzz.sh). Only bytes that the reader looks at as its tables
 * are spoilt: the sound image is read once, and each page that came through the small reads' cache is remembered.
 * One line for each round goes to FSFUZZ_LOG, if set: a sum of all that was read. Two builds whose fresh memory differs
 * (fuzz.sh makes them) must give the same sums, or something was used that nobody had written.
 */
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <unistd.h>

#include "../../src/volume.h"
#include "../../src/lz4.c"
#include "../../src/super.c"
#include "../../src/slot.c"
#include "../../src/ext4.c"
#include "../../src/erofs.c"
#include "../../src/fsfat.c"
#include "../../src/exfat.c"
#include "../../src/volume.c"

#ifndef FILL
#define FILL 0xa5               /* what fresh memory holds */
#endif
#define WORK (1u << 20)
#define READS_MAX 3000000u      /* reads of the volume in one round: a sound image takes a few thousand */
#define SECONDS_MAX 10          /* ... and the time of one round that reads nothing more */

static uint8_t *image;
static uint64_t image_size;
static uint64_t reads, sum, round_now, seed;
static int learning, in_super;
static const char *doing = "";
static uint32_t *pages;         /* the pages tables were read from */
static unsigned pages_n;
static uint8_t *page_seen;

static void
die(const char *what)
{
	char line[200];
	int n = snprintf(line, sizeof(line), "fsfuzz: %s, %s: round %llu of seed %llu\n", what, doing,
			 (unsigned long long)round_now, (unsigned long long)seed);
	(void)!write(2, line, (size_t)n);
	_exit(3);
}

#if __has_feature(address_sanitizer)
void __sanitizer_set_death_callback(void (*)(void));
static void
on_death(void)
{
	fprintf(stderr, "fsfuzz: stopped by the sanitizer, %s: round %llu of seed %llu\n", doing, (unsigned long long)round_now,
		(unsigned long long)seed);
}
#endif

static void on_alarm(int s) { (void)s; die("no end (by time)"); }

static int
mem_read(void *ctx, uint64_t off, uint64_t len, void *buf)
{
	(void)ctx;
	if (++reads > READS_MAX)
		die("no end (by reads)");
	if (off > image_size || len > image_size - off)
		return 0;       /* (as the storage says it: a block it does not have) */
	if (learning && len <= 4096) {
		for (uint64_t p = off / 4096; p <= (off + len - 1) / 4096; p++) {
			if (!page_seen[p]) {
				page_seen[p] = 1;
				pages[pages_n++] = (uint32_t)p;
			}
		}
	}
	memcpy(buf, image + off, len);
	return 1;
}

static uint64_t rng;
static uint64_t
rnd(void)
{
	rng ^= rng << 13;
	rng ^= rng >> 7;
	rng ^= rng << 17;
	return rng * 0x2545f4914f6cdd1dull;
}

static void
add(const void *p, uint64_t n)
{
	const uint8_t *b = p;
	while (n--)
		sum = (sum ^ *b++) * 0x100000001b3ull;
}

static uint8_t *
fresh(uint64_t n)
{
	uint8_t *p = malloc(n);
	memset(p, FILL, n);
	return p;
}

/* a file's bytes as the loader takes them: whole when small, else its start, middle and end */
static void
take(struct fs *fs, struct fs_node *node)
{
	uint64_t at[3] = { 0, node->size / 2, node->size > 9000 ? node->size - 9000 : 0 };
	for (unsigned i = 0; i < (node->size > 20000 ? 3 : 1); i++) {
		uint64_t n = i || node->size > 20000 ? 9000 + i : node->size + 10;
		uint8_t *buf = fresh(n);        /* (its own, so that a byte too many is seen) */
		int64_t got = fs_read(fs, node, at[i], n, buf);
		if (got > (int64_t)n)
			die("more was read than asked for");
		add(&got, sizeof(got));
		if (got > 0)
			add(buf, (uint64_t)got);
		free(buf);
	}
}

static struct fs *the_fs;
static unsigned files;
static int
walked(void *arg, const char *path, struct fs_node *node)
{
	(void)arg;
	add(path, strlen(path));
	add(&node->size, 8);
	if (files++ < 60)
		take(the_fs, node);
	return 0;
}

static int
listed(void *arg, const char *name, struct fs_node *node)
{
	(void)arg;
	add(name, strlen(name));
	add(&node->id, 8);
	return 0;
}

static void
use_volume(const struct vol *v)
{
	static const char *const paths[] = { "/firmware/a660_sqe.fw", "/etc/firmware/wpss.b07", "/firmware/link_relative.fw",
		"/etc/firmware/gmu_absolute.bin", "/firmware/../etc/./firmware/zeros.bin", "/etc/firmware/compressible.txt",
		"/firmware/image/wpss.b07" };
	struct fs *fs = (struct fs *)fresh(sizeof(*fs));
	uint8_t *work = fresh(WORK);

	doing = "mounting";
	int r = fs_mount(fs, v, work, WORK);
	add(&r, sizeof(r));
	if (r == FS_OK) {
		fs->mount_at = "/vendor";
		the_fs = fs;
		files = 0;
		doing = "walking";
		r = fs_walk(fs, "/", "*", 3, walked, NULL);
		add(&r, sizeof(r));
		for (unsigned i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
			struct fs_node node;
			doing = paths[i];
			r = fs_lookup(fs, paths[i], &node);
			add(&r, sizeof(r));
			if (r == FS_OK)
				take(fs, &node);
			if (r == FS_ELSEWHERE)
				add(fs->elsewhere, strlen(fs->elsewhere));
		}
		struct fs_node dir;
		doing = "listing";
		if ((r = fs_lookup(fs, "/big dir", &dir)) == FS_OK)
			r = fs_list(fs, &dir, listed, NULL);
		add(&r, sizeof(r));
	}
	free(work);
	free(fs);
}

static int
part_named(void *arg, const char *name, uint64_t size)
{
	(void)arg;
	add(name, strlen(name));
	add(&size, 8);
	return 0;
}

static int
no_device(const char *name, struct vol *out)
{
	add(name, strlen(name));
	out->read = mem_read;
	out->ctx = 0;
	out->size = image_size;
	return 1;
}

static void
use(int super)
{
	struct vol v = { mem_read, 0, image_size };

	reads = 0;
	sum = 0xcbf29ce484222325ull;
	alarm(SECONDS_MAX);
	if (super) {
		uint64_t size = 65536;
		uint8_t *meta = fresh(size);
		struct super_part *part = (struct super_part *)fresh(sizeof(*part));
		static const char *const names[] = { "vendor", "odm", "system" };
		doing = "listing super";
		int r = super_list(&v, "_a", meta, size, part_named, NULL);
		add(&r, sizeof(r));
		for (unsigned i = 0; i < 3; i++) {
			doing = "finding in super";
			r = super_find(&v, names[i], "_a", no_device, meta, size, part);
			add(&r, sizeof(r));
			if (r == FS_OK)
				use_volume(&part->vol);
		}
		free(part);
		free(meta);
	} else {
		use_volume(&v);
	}
	alarm(0);
}

struct patch { uint64_t at; uint8_t old[8]; unsigned n; };

/* one number of 1, 2, 4 or 8 bytes made another: 0, all ones, one more or less, a bit, a power of two, any, a neighbour's */
static void
spoil(struct patch *p)
{
	uint64_t page = (uint64_t)pages[rnd() % pages_n] * 4096;
	if (in_super && rnd() % 2)      /* (super's own tables: the geometry, and the header of slot 0's copy) */
		page = rnd() % 8 ? 12288 : 4096;
	uint64_t end = page + 4096 < image_size ? page + 4096 : image_size;

	p->n = 1u << rnd() % 4;
	for (unsigned tries = 0; tries < 40; tries++) {         /* (where something is written, for the most part) */
		p->at = (page + rnd() % (end - page)) & ~(uint64_t)(p->n - 1);
		if (image[p->at] || rnd() % 16 == 0)
			break;
	}
	uint64_t v = 0;
	memcpy(p->old, image + p->at, p->n);
	memcpy(&v, p->old, p->n);
	switch (rnd() % 9) {
	case 0: v = 0; break;
	case 1: v = ~0ull; break;
	case 2: v++; break;
	case 3: v--; break;
	case 4: v ^= 1ull << rnd() % (8 * p->n); break;
	case 5: v = 1ull << rnd() % (8 * p->n); break;
	case 6: v = rnd(); break;
	case 7: v = rnd() % 64; break;
	default: memcpy(&v, image + (page + rnd() % (end - page - 8)), 8); break;
	}
	memcpy(image + p->at, &v, p->n);
}

static void
lz4_round(void)
{
	uint64_t n = rnd() % 300, room = rnd() % 600, start = rnd() % 64;
	uint8_t *in = malloc(n + 1), *out = fresh(start + room + 1);
	uint8_t *in_tight = (uint8_t *)malloc(n ? n : 1);

	for (uint64_t i = 0; i < n; i++)
		in[i] = rnd() % 3 ? (uint8_t)(rnd() % 8) : rnd() % 4 ? (uint8_t)rnd() : 255;
	memcpy(in_tight, in, n);
	uint8_t *tight = realloc(out, start + room ? start + room : 1);
	for (uint64_t i = 0; i < start; i++)
		tight[i] = (uint8_t)i;
	int64_t got = lz4_block_after(in_tight, n, tight, start, room, rnd() % 4 ? rnd() % 700 : ~0ull);
	if (got > (int64_t)room)
		die("more was written than there is room for");
	sum = 1;
	add(&got, 8);
	if (got > 0)
		add(tight, start + (uint64_t)got);
	free(in);
	free(in_tight);
	free(tight);
}

int
main(int argc, char **argv)
{
	if (argc < 4)
		return fprintf(stderr, "usage: see fsfuzz.c\n"), 2;
	uint64_t rounds = strtoull(argv[2], 0, 0);
	seed = strtoull(argv[3], 0, 0);
	int super = argc > 4 && !strcmp(argv[4], "super"), lz4 = argc > 4 && !strcmp(argv[4], "lz4");
	const char *log_name = getenv("FSFUZZ_LOG"), *only = getenv("FSFUZZ_ROUND"), *from = getenv("FSFUZZ_FROM");
	FILE *log = log_name ? fopen(log_name, "w") : 0;
	uint64_t whole = 0;

	signal(SIGALRM, on_alarm);
	in_super = super;
#if __has_feature(address_sanitizer)
	__sanitizer_set_death_callback(on_death);
#endif
	if (!lz4) {
		FILE *f = fopen(argv[1], "rb");
		if (!f)
			return perror(argv[1]), 2;
		fseeko(f, 0, SEEK_END);
		image_size = (uint64_t)ftello(f);
		rewind(f);
		image = malloc(image_size);
		if (fread(image, 1, image_size, f) != image_size)
			return perror(argv[1]), 2;
		fclose(f);
		pages = malloc((image_size / 4096 + 1) * sizeof(*pages));
		page_seen = calloc(1, image_size / 4096 + 1);
		learning = 1;
		use(super);
		learning = 0;
		whole = sum;
		printf("fsfuzz: %llu reads of the sound image, its tables in %u pages\n", (unsigned long long)reads, pages_n);
		if (!pages_n)
			return fprintf(stderr, "fsfuzz: nothing read\n"), 2;
	}
	uint64_t same = 0;
	for (round_now = only ? strtoull(only, 0, 0) : from ? strtoull(from, 0, 0) : 0; round_now < rounds; round_now++) {
		struct patch p[6];
		unsigned n = 0;
		rng = (seed + 1) * 0x9e3779b97f4a7c15ull ^ (round_now + 1) * 0xd1342543de82ef95ull;
		for (unsigned i = 0; i < 4; i++)
			rnd();
		if (lz4) {
			lz4_round();
		} else {
			for (unsigned k = 1 + rnd() % 3 + (rnd() % 8 == 0) * 3; n < k; n++)
				spoil(&p[n]);
			if (only)
				for (unsigned i = 0; i < n; i++)
					printf("  byte %llu: %u bytes, 0x%llx\n", (unsigned long long)p[i].at, p[i].n,
					       (unsigned long long)fs_le64((uint8_t[8]){ image[p[i].at], p[i].n > 1 ? image[p[i].at + 1] : 0 }));
			use(super);
			while (n--)
				memcpy(image + p[n].at, p[n].old, p[n].n);
			same += sum == whole;
		}
		if (log)
			fprintf(log, "%llu %016llx\n", (unsigned long long)round_now, (unsigned long long)sum);
		if (only)
			break;
	}
	if (!lz4 && !only) {
		use(super);
		if (sum != whole)
			return fprintf(stderr, "fsfuzz: the image put back does not read as it did\n"), 1;
		printf("fsfuzz: %llu rounds, seed %llu: %llu changed what was read\n", (unsigned long long)rounds,
		       (unsigned long long)seed, (unsigned long long)(rounds - same));
	}
	if (log)
		fclose(log);
	return 0;
}
