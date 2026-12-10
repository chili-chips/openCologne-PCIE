// SPDX-FileCopyrightText: 2026 Chili.CHIPS
//
// SPDX-License-Identifier: BSD-3-Clause

//==========================================================================
// openCologne-PCIE * NLnet-sponsored open-source implementation
//--------------------------------------------------------------------------
// Description:
//   ep-link-test: a lab test of our EP from the Linux host (a Raspberry Pi
//   CM5, a PC), run as root. Two phases:
//     idle     a known value written once, then one 1-DW read of it a
//              second, checked: the link stays up
//     traffic  every 5 s a burst of posted 1-DW writes to BAR0, timed (MB/s)
//              and checked by reading back the last ones; then a write of a
//              known value and single 1-DW reads of it, spaced, each timed
//              (read latency) and checked
//   A read that comes back all ones (no answer: a UR or a Completion
//   Timeout) is a mismatch. Every second, in both: the root port's AER and
//   its Link Status (speed, width, a retrain or a drop). AER: with Linux's
//   AER driver on the root port, that driver's counters in sysfs (aer_dev_*),
//   nothing written, as the driver reads and clears the status registers
//   itself; without it, the status registers, read and cleared (RW1C). The EP
//   has no AER; its own view are the link counters in its Vendor-Specific
//   Capability (../../../2.rtl/link_counters.sv), read every second, never
//   cleared (a clear would lose the events between the read and the write):
//   a phase reports what they grew by. -c only prints them, as they are, and
//   ends: what happened since power-up or the last clear, also after the link
//   was down.
//   BAR0 holds 4 KB of PIO memory, any DWORD: by default (top_pkg
//   PLUS_EDUBOS5 0) a hw_pio, block RAM answered in hardware
//   (../../../2.rtl/5.tlp/hw_pio.sv); with PLUS_EDUBOS5 1 the firmware's,
//   answered by the CPU (../../../3.sw/EP/main.c). With -b 2 the same test
//   runs in BAR2, the Burst PIO block RAM, a hw_pio too: its first 4 KB.
//
//   Build on the host: gcc -O2 -o ep-link-test ep-link-test.c
//   Usage: sudo ./ep-link-test [-d BDF] [-b BAR] [-i IDLE_S] [-t TRAFFIC_S]
//                              [-n BURST] [-m READS] [-g READ_GAP_US] [-c]
//     -d  the EP (default: the first device 1397:CC00)
//     -b  0 (default: BAR0's PIO, hardware or firmware) or 2 (Burst PIO)
//     -i  idle phase, s (default 600)      -t  traffic phase, s (default 600)
//     -n  writes in a burst (default 20000) -m reads after a burst (default 500)
//     -g  gap between those reads, us (default 20)
//     -c  print the EP's link counters and end; nothing is cleared
//   Exit 0 (PASS) when the link held (no drop, no retrain), the root port saw
//   no uncorrectable error, and at least one read was checked and every one
//   came back right; else 1, with the reasons.
//==========================================================================

#include <dirent.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static const uint16_t EP_VENDOR = 0x1397, EP_DEVICE = 0xCC00;   // 2.rtl/top_pkg.sv
static const size_t   WIN_SIZE = 4096;   // BAR0: its 4 KB PIO memory; BAR2: its first 4 KB

// the PCI devices in sysfs; EP_LINK_TEST_SYSFS points it at a mock tree
// (test-ep-link-test.sh)
static const char *sysfs = "/sys/bus/pci/devices";
static char ep_bdf[NAME_MAX + 1], rp_bdf[NAME_MAX + 1];
static int  rp_cfg = -1, ep_cfg = -1, ep_cnt;    // ep_cnt: the EP's link counters, 0 if it has none
static int  rp_pcie_cap, rp_aer_cap;

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

static uint32_t cfg_rd(int fd, int off, int n)
{
    uint32_t v = 0;
    if (pread(fd, &v, n, off) != n) {
        return 0xFFFFFFFF;
    }
    return v;
}

// a sysfs file of a device: its first line
static int sys_read(const char *bdf, const char *name, char *buf, size_t len)
{
    char  p[PATH_MAX];
    FILE *f;
    snprintf(p, sizeof p, "%s/%s/%s", sysfs, bdf, name);
    if (!(f = fopen(p, "r")) || !fgets(buf, (int)len, f)) {
        if (f) fclose(f);
        return -1;
    }
    fclose(f);
    return 0;
}

static int find_ep(void)
{
    DIR           *d = opendir(sysfs);
    struct dirent *e;
    char           v[32], dv[32];
    if (!d) return -1;
    while ((e = readdir(d))) {
        if (e->d_name[0] == '.') continue;
        if (sys_read(e->d_name, "vendor", v, sizeof v) || sys_read(e->d_name, "device", dv, sizeof dv)) continue;
        if (strtoul(v, 0, 16) == EP_VENDOR && strtoul(dv, 0, 16) == EP_DEVICE) {
            snprintf(ep_bdf, sizeof ep_bdf, "%s", e->d_name);
            closedir(d);
            return 0;
        }
    }
    closedir(d);
    return -1;
}

// the root port: the EP's parent in sysfs; its PCIe and AER capabilities
static int find_rp(void)
{
    char p[PATH_MAX], r[PATH_MAX];
    snprintf(p, sizeof p, "%s/%s", sysfs, ep_bdf);
    if (!realpath(p, r)) return -1;
    snprintf(rp_bdf, sizeof rp_bdf, "%s", basename(dirname(r)));
    snprintf(p, sizeof p, "%s/%s/config", sysfs, rp_bdf);
    if ((rp_cfg = open(p, O_RDWR)) < 0) return -1;
    for (int c = cfg_rd(rp_cfg, 0x34, 1) & 0xFC, n = 0; c >= 0x40 && n < 48; n++) {
        uint32_t h = cfg_rd(rp_cfg, c, 2);
        if ((h & 0xFF) == 0x10) rp_pcie_cap = c;
        c = (h >> 8) & 0xFC;
    }
    for (int c = 0x100, n = 0; c && n < 64; n++) {
        uint32_t h = cfg_rd(rp_cfg, c, 4);
        if (h == 0 || h == 0xFFFFFFFF) break;
        if ((h & 0xFFFF) == 0x0001) rp_aer_cap = c;
        c = (h >> 20) & 0xFFC;
    }
    return 0;
}

// AER Correctable Status bits, as counted, and their names in the kernel's
// aer_dev_correctable
static const struct { int bit; const char *name, *drv; } COR[] = {
    {0, "receiver error", "RxErr"}, {6, "bad TLP", "BadTLP"}, {7, "bad DLLP", "BadDLLP"},
    {8, "replay rollover", "Rollover"}, {12, "replay timeout", "Timeout"},
};
enum { N_COR = sizeof COR / sizeof COR[0] };

// The root port's AER, two ways. With Linux's AER driver bound to it (the
// files aer_dev_* in sysfs) the driver owns the status registers: it reads
// and clears them on its interrupt, so this tool must not clear them behind
// its back. It reads the driver's counters instead (events, per error kind),
// and writes nothing. Without the driver: the status registers, read and
// cleared (RW1C) each second; then a count is the seconds with the bit set.
static int aer_sysfs;

// one counter out of an aer_dev_* file ("name value" lines); -1 if none
static long aer_count(const char *file, const char *name)
{
    char  p[PATH_MAX], n[64];
    long  v, r = -1;
    FILE *f;
    snprintf(p, sizeof p, "%s/%s/%s", sysfs, rp_bdf, file);
    if (!(f = fopen(p, "r"))) return -1;
    while (fscanf(f, "%63s %ld", n, &v) == 2) {
        if (!strcmp(n, name)) r = v;
    }
    fclose(f);
    return r;
}

// the driver's counters now: COR[] in c[], fatal + non-fatal in *u
static void aer_counts(long c[N_COR], long *u)
{
    for (int i = 0; i < N_COR; i++) c[i] = aer_count("aer_dev_correctable", COR[i].drv);
    *u = aer_count("aer_dev_fatal", "TOTAL_ERR_FATAL") + aer_count("aer_dev_nonfatal", "TOTAL_ERR_NONFATAL");
}

// whether the driver's counters are there: all three files
static int aer_driver(void)
{
    return aer_count("aer_dev_correctable", "TOTAL_ERR_COR") >= 0 && aer_count("aer_dev_fatal", "TOTAL_ERR_FATAL") >= 0 &&
           aer_count("aer_dev_nonfatal", "TOTAL_ERR_NONFATAL") >= 0;
}

// The EP's link counters: 12 of 8 bits that stop at 255, in three DWs
static const char *const CNT[] = {
    "L0 exits", "link downs", "code errors", "disparity errors", "bad TLPs", "bad DLLPs", "Naks sent", "duplicate TLPs",
    "Naks received", "replay timeouts", "replay rollovers", "RX buffer errors",
};
enum { N_CNT = sizeof CNT / sizeof CNT[0] };

// its Vendor-Specific Capability: ID 09h, 16 bytes, revision 1. Only read:
// a clear (a write of 0) would lose the events between the read and the write
static void find_counters(void)
{
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s/%s/config", sysfs, ep_bdf);
    if ((ep_cfg = open(p, O_RDONLY)) < 0) return;
    for (int c = cfg_rd(ep_cfg, 0x34, 1) & 0xFC, n = 0; c >= 0x40 && n < 48; n++) {
        uint32_t h = cfg_rd(ep_cfg, c, 4);
        if ((h & 0xFFFF00FF) == 0x01100009) ep_cnt = c + 4;
        c = (h >> 8) & 0xFC;
    }
}

// Reads them into v[]. Returns -1 if the EP does not answer (all ones)
static int read_counters(uint8_t v[N_CNT])
{
    uint32_t d[N_CNT / 4], ones = 0xFFFFFFFF;
    for (int i = 0; i < N_CNT / 4; i++) ones &= d[i] = cfg_rd(ep_cfg, ep_cnt + 4 * i, 4);
    if (ones == 0xFFFFFFFF) return -1;
    for (int i = 0; i < N_CNT; i++) v[i] = (uint8_t)(d[i / 4] >> (8 * (i % 4)));
    return 0;
}

struct phase {
    int         cnt[N_CNT], cnt_sat[N_CNT];   // cnt_sat: the counter reached 255, cnt is a lower bound
    const char *name;
    int         secs, cor[N_COR], uncor, retrains, drops;
    int         bursts, mismatches, ones, checked, reads;   // ones: reads that came back all ones
    double      mbs_min, mbs_max, mbs_sum, lat_min, lat_max, lat_sum;
};

// what the last tick saw: the EP's link counters, the AER driver's counters
static uint8_t cnt_last[N_CNT];
static int     cnt_valid;
static long    aer_cor_last[N_COR], aer_uncor_last;

// one read checked against its expected value; all ones is the answer of no
// one (a UR or a Completion Timeout), counted apart too
static void check(struct phase *p, uint32_t got, uint32_t exp)
{
    p->checked++;
    p->mismatches += got != exp;
    p->ones += got == 0xFFFFFFFF;
}

static uint16_t link_status(void)
{
    return rp_pcie_cap ? (uint16_t)cfg_rd(rp_cfg, rp_pcie_cap + 0x12, 2) : 0;
}

// once a second: the root port's AER (the driver's counters, or the status
// registers, then cleared), the EP's link counters (what they grew by) and
// the root port's Link Status
static void tick(struct phase *p, uint16_t *ls_last)
{
    p->secs++;
    if (aer_sysfs) {
        long c[N_COR], u;
        aer_counts(c, &u);
        for (int i = 0; i < N_COR; i++) {
            p->cor[i] += (int)(c[i] - aer_cor_last[i]);
            aer_cor_last[i] = c[i];
        }
        p->uncor += (int)(u - aer_uncor_last);
        aer_uncor_last = u;
    } else if (rp_aer_cap) {
        uint32_t u = cfg_rd(rp_cfg, rp_aer_cap + 0x04, 4), c = cfg_rd(rp_cfg, rp_aer_cap + 0x10, 4);
        for (int i = 0; i < N_COR; i++) p->cor[i] += (c >> COR[i].bit) & 1;
        p->uncor += u != 0;
        if (pwrite(rp_cfg, &c, 4, rp_aer_cap + 0x10) != 4 || pwrite(rp_cfg, &u, 4, rp_aer_cap + 0x04) != 4) {
            perror("AER clear");
        }
    }
    // a counter that went down was cleared (PERST#, a new bitstream, -c's
    // setpci): then all it holds is new
    uint8_t v[N_CNT];
    if (ep_cnt && !read_counters(v)) {
        for (int i = 0; i < N_CNT; i++) {
            p->cnt[i] += (cnt_valid && v[i] >= cnt_last[i]) ? v[i] - cnt_last[i] : v[i];
            p->cnt_sat[i] |= v[i] == 255;
            cnt_last[i] = v[i];
        }
        cnt_valid = 1;
    }
    uint16_t ls = link_status();
    if ((ls & 0x0800) || (ls & 0x0F) != (*ls_last & 0x0F) || (ls & 0x03F0) != (*ls_last & 0x03F0)) p->retrains++;
    if (!(ls & 0x03F0)) p->drops++;   // width 0: no link
    *ls_last = ls;
}

static void burst_and_reads(volatile uint32_t *bar, struct phase *p, int n, int m, int gap_us)
{
    int    words = WIN_SIZE / 4;
    double t0    = now_s();
    for (int i = 0; i < n; i++) bar[i % words] = 0x9E3779B9u * (uint32_t)i;
    (void)bar[0];                                       // a read: the writes are out (posted, ordered)
    double mbs = 4.0 * n / (now_s() - t0) / 1e6;
    for (int i = (n > words ? n - words : 0); i < n; i++) {
        check(p, bar[i % words], 0x9E3779B9u * (uint32_t)i);
    }
    p->mbs_min = p->bursts ? (mbs < p->mbs_min ? mbs : p->mbs_min) : mbs;
    p->mbs_max = mbs > p->mbs_max ? mbs : p->mbs_max;
    p->mbs_sum += mbs;
    p->bursts++;

    uint32_t v = 0x5A5A0000u | (uint32_t)p->bursts;
    bar[1] = v;
    for (int i = 0; i < m; i++) {
        double   t = now_s();
        uint32_t r = bar[1];
        double   l = (now_s() - t) * 1e6;                // us
        check(p, r, v);
        p->lat_min = p->reads ? (l < p->lat_min ? l : p->lat_min) : l;
        p->lat_max = l > p->lat_max ? l : p->lat_max;
        p->lat_sum += l;
        p->reads++;
        usleep(gap_us);
    }
}

static void report(const struct phase *p)
{
    printf("%-8s %d s:", p->name, p->secs);
    for (int i = 0; i < N_COR; i++) printf(" %s %d,", COR[i].name, p->cor[i]);
    printf(" uncorrectable %d (%s); retrains %d, link down %d s\n", p->uncor,
           aer_sysfs ? "AER driver's counts" : rp_aer_cap ? "seconds with it set" : "no AER", p->retrains, p->drops);
    if (ep_cnt) {
        printf("         the EP counted:");
        for (int i = 0; i < N_CNT; i++) printf("%s %s %d%s", i ? "," : "", CNT[i], p->cnt[i], p->cnt_sat[i] ? "+" : "");
        printf("\n");
    }
    if (p->bursts) {
        printf("         %d bursts: %.2f / %.2f / %.2f MB/s (min / mean / max)", p->bursts, p->mbs_min,
               p->mbs_sum / p->bursts, p->mbs_max);
        if (p->reads) {
            printf("; %d reads: %.2f / %.2f / %.2f us", p->reads, p->lat_min, p->lat_sum / p->reads, p->lat_max);
        }
        printf("\n");
    }
    printf("         %d reads checked, %d mismatches (%d of them all ones: no answer)\n", p->checked, p->mismatches,
           p->ones);
}

int main(int argc, char **argv)
{
    int idle_s = 600, traffic_s = 600, n = 20000, m = 500, gap_us = 20, bar_n = 0, only_cnt = 0, o;
    if (getenv("EP_LINK_TEST_SYSFS")) sysfs = getenv("EP_LINK_TEST_SYSFS");
    while ((o = getopt(argc, argv, "d:b:i:t:n:m:g:c")) != -1) {
        switch (o) {
            case 'd': snprintf(ep_bdf, sizeof ep_bdf, "%s", optarg); break;
            case 'b': bar_n = atoi(optarg); break;
            case 'i': idle_s = atoi(optarg); break;
            case 't': traffic_s = atoi(optarg); break;
            case 'n': n = atoi(optarg); break;
            case 'm': m = atoi(optarg); break;
            case 'g': gap_us = atoi(optarg); break;
            case 'c': only_cnt = 1; break;
            default: fprintf(stderr, "usage: %s [-d BDF] [-b 0|2] [-i S] [-t S] [-n N] [-m N] [-g US] [-c]\n", argv[0]); return 2;
        }
    }
    if (bar_n != 0 && bar_n != 2) {
        fprintf(stderr, "-b: BAR0 (PIO) or BAR2 (Burst PIO), not %d\n", bar_n);
        return 2;
    }
    if (!ep_bdf[0] && find_ep()) {
        fprintf(stderr, "no device %04X:%04X: rescan the bus (echo 1 > /sys/bus/pci/rescan)\n", EP_VENDOR, EP_DEVICE);
        return 2;
    }
    find_counters();
    if (only_cnt) {
        uint8_t v[N_CNT];
        if (!ep_cnt || read_counters(v)) {
            fprintf(stderr, "EP %s: no link counters (run as root; an older bitstream has none)\n", ep_bdf);
            return 2;
        }
        for (int i = 0; i < N_CNT; i++) printf("%-18s %3d%s\n", CNT[i], v[i], v[i] == 255 ? " or more" : "");
        return 0;
    }
    if (find_rp()) {
        perror("root port config (run as root)");
        return 2;
    }
    aer_sysfs = aer_driver();

    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s/%s/enable", sysfs, ep_bdf);
    int fe = open(p, O_WRONLY);
    if (fe >= 0) { if (write(fe, "1", 1) != 1) perror("enable"); close(fe); }
    snprintf(p, sizeof p, "%s/%s/resource%d", sysfs, ep_bdf, bar_n);
    int fd = open(p, O_RDWR | O_SYNC);
    volatile uint32_t *bar = fd < 0 ? MAP_FAILED : mmap(0, WIN_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (bar == MAP_FAILED) {
        fprintf(stderr, "BAR%d (%s): ", bar_n, bar_n ? "built with PLUS_BAR2_BURSTPIO?" : "the PIO");
        perror("");
        return 2;
    }
    printf("EP %s, root port %s (AER %s), BAR%d word 0: 0x%08X\n", ep_bdf, rp_bdf, rp_aer_cap ? "yes" : "none", bar_n,
           bar[0]);

    uint16_t     ls   = link_status();
    struct phase idle = {.name = "idle"}, traffic = {.name = "traffic"};
    tick(&idle, &ls);                                     // what came before: cleared, or the counters' start
    idle = (struct phase){.name = "idle"};
    const uint32_t IDLE_MARK = 0x1D1E0000u | (uint32_t)(getpid() & 0xFFFF);
    bar[2] = IDLE_MARK;                                   // word 2: the traffic phase uses words 0 and 1 last
    for (int s = 0; s < idle_s; s++) {
        check(&idle, bar[2], IDLE_MARK);
        sleep(1);
        tick(&idle, &ls);
    }
    for (double t_end = now_s() + traffic_s, next = now_s(); now_s() < t_end;) {
        if (now_s() >= next) {
            burst_and_reads(bar, &traffic, n, m, gap_us);
            next += 5.0;
        }
        sleep(1);
        tick(&traffic, &ls);
    }
    report(&idle);
    report(&traffic);
    int fail = 0;
    if (idle.drops + traffic.drops) fail = printf("FAIL: the link went down\n");
    if (idle.retrains + traffic.retrains) fail = printf("FAIL: the link retrained\n");
    if (idle.uncor + traffic.uncor) fail = printf("FAIL: uncorrectable errors at the root port\n");
    if (idle.mismatches + traffic.mismatches) fail = printf("FAIL: reads came back wrong\n");
    if (idle.checked + traffic.checked == 0) fail = printf("FAIL: no read was checked (-i 0 and -t 0?)\n");
    if (!fail) printf("PASS\n");
    return fail ? 1 : 0;
}

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Nov 24, 2026
// -----------------------------------------------------------------------------
