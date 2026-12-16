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
//   cleared: twelve 32-bit counters that wrap (revision 2), so a phase
//   reports what they grew by, mod 2^32. All twelve count trouble, so any
//   growth fails the run. From the code and disparity errors and the bits
//   the EP received (the seconds counted x the link rate x the lanes, 10 bits
//   a symbol on the line), a phase also prints an upper bound of the EP's
//   receive bit error rate, at 95 % confidence (Poisson). A word with
//   several errors counts once, so the errors are a lower bound on the bit
//   errors. An older bitstream has revision 1 (8-bit counters that stop at
//   255): printed as before, neither judged nor used for a BER. -c only
//   prints them, as they are, and ends: what happened since power-up or the
//   last clear, also after the link was down.
//   BAR0 holds 4 KB of PIO memory, any DWORD: by default (top_pkg
//   PLUS_EDUBOS5 0) a hw_pio, block RAM answered in hardware
//   (../../../2.rtl/5.tlp/hw_pio.sv); with PLUS_EDUBOS5 1 the firmware's,
//   answered by the CPU (../../../3.sw/EP/main.c). With -b 2 the same test
//   runs in BAR2, the Burst PIO block RAM, a hw_pio too: its first 4 KB.
//   -e MODE[:N] (a bitstream built with PLUS_ERR_INJ = 1, revision 3): an
//   inject phase between the two, as long as traffic: the EP corrupts one TLP
//   in N it sends (mode 1 an LCRC bit, 2 an invalid 8b/10b code; never a
//   replay), while the host reads 1,000 times a second. Each must be one Nak
//   the EP received and one error the root port counted (bad TLP, receiver
//   error): that shows the root port counts what it gets wrong. The traffic
//   phase after it, injection off, then gives a bound of the EP -> host BER
//   from the root port's errors.
//
//   Build on the host: gcc -O2 -o ep-link-test ep-link-test.c -lm
//   Usage: sudo ./ep-link-test [-d BDF] [-b BAR] [-i IDLE_S] [-t TRAFFIC_S]
//                              [-n BURST] [-m READS] [-g READ_GAP_US] [-c] [-e MODE[:N]]
//     -d  the EP (default: the first device 1397:CC00)
//     -b  0 (default: BAR0's PIO, hardware or firmware) or 2 (Burst PIO)
//     -i  idle phase, s (default 600)      -t  traffic phase, s (default 600)
//     -n  writes in a burst (default 20000) -m reads after a burst (default 500)
//     -g  gap between those reads, us (default 20)
//     -c  print the EP's link counters and end; nothing is cleared
//     -e  error injection: MODE 1 or 2, one TLP in N (default 100)
//   Exit 0 (PASS) when the link held (no drop, no retrain), the root port saw
//   no uncorrectable error, the EP's link counters (revision 2) did not grow,
//   and at least one read was checked and every one came back right; with -e
//   also each TLP corrupted counted as above; else 1, with the reasons.
//==========================================================================

#include <dirent.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <math.h>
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
static int  ep_cnt_rev;                          // ... their revision: 1 (8 bits), 2 (32 bits), 3 (2 and error injection)
static int  inj_mode, inj_every = 100;          // -e MODE[:N]: the EP's error injection (revision 3)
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

// The EP's link counters, in the order of their DWs (revision 2) or bytes
// (revision 1). Code and disparity errors: the receive bit errors
static const char *const CNT[] = {
    "L0 exits", "link downs", "code errors", "disparity errors", "bad TLPs", "bad DLLPs", "Naks sent", "duplicate TLPs",
    "Naks received", "replay timeouts", "replay rollovers", "RX buffer errors",
};
enum { N_CNT = sizeof CNT / sizeof CNT[0], CNT_CODE = 2, CNT_DISP = 3, CNT_NAK_RCVD = 8 };
enum { COR_RXERR = 0, COR_BADTLP = 1, COR_BADDLLP = 2 };   // in COR[]
enum { INJ_CTL = 0x30, INJ_CNT = 0x34 };                  // revision 3: from the first counter

// its Vendor-Specific Capability, ID 09h: revision 2, 52 bytes, a 32-bit
// counter a DW, wrapping; revision 3, 60 bytes, the same and the error
// injection's control word and count (PLUS_ERR_INJ); or revision 1, 16 bytes,
// four 8-bit counters a DW, stopping at 255. Only read: a clear (a write of 0)
// would lose the events between the read and the write. Written only with -e:
// the control word
static void find_counters(void)
{
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s/%s/config", sysfs, ep_bdf);
    if ((ep_cfg = open(p, inj_mode ? O_RDWR : O_RDONLY)) < 0) return;
    for (int c = cfg_rd(ep_cfg, 0x34, 1) & 0xFC, n = 0; c >= 0x40 && n < 48; n++) {
        uint32_t h = cfg_rd(ep_cfg, c, 4);
        if ((h & 0xFFFF00FF) == 0x033C0009 || (h & 0xFFFF00FF) == 0x02340009 || (h & 0xFFFF00FF) == 0x01100009) {
            ep_cnt     = c + 4;
            ep_cnt_rev = (int)(h >> 24);
        }
        c = (h >> 8) & 0xFC;
    }
}

// Reads them into v[]. Returns -1 if the EP does not answer (all ones)
static int read_counters(uint32_t v[N_CNT])
{
    int      dws = ep_cnt_rev >= 2 ? N_CNT : N_CNT / 4;
    uint32_t d[N_CNT], ones = 0xFFFFFFFF;
    for (int i = 0; i < dws; i++) ones &= d[i] = cfg_rd(ep_cfg, ep_cnt + 4 * i, 4);
    if (ones == 0xFFFFFFFF) return -1;
    for (int i = 0; i < N_CNT; i++) v[i] = ep_cnt_rev >= 2 ? d[i] : (uint8_t)(d[i / 4] >> (8 * (i % 4)));
    return 0;
}

struct phase {
    unsigned long long cnt[N_CNT];
    int                cnt_sat[N_CNT];   // revision 1: the counter reached 255, cnt is a lower bound
    double             cnt_s, bits;      // the time the counters' growth covers, the bits received in it
    int                rate_guessed;     // no Link Status: 2.5 GT/s x1 assumed
    uint16_t           ls;               // the Link Status of the last bits counted
    const char        *name;
    int                secs, cor[N_COR], uncor, retrains, drops;
    int                bursts, mismatches, ones, checked, reads;   // ones: reads that came back all ones
    double             mbs_min, mbs_max, mbs_sum, lat_min, lat_max, lat_sum;
};

// what the last tick saw: the EP's link counters, and when; the AER driver's counters
static uint32_t cnt_last[N_CNT];
static int      cnt_valid;
static double   cnt_t_last;
static long     aer_cor_last[N_COR], aer_uncor_last;

// 95 % upper bound of the mean of a Poisson count k: the lambda whose
// P(X <= k) is 0.05, i.e. chi-square(0.95, 2k + 2) / 2. Exact (bisection) up
// to k = 100, Wilson-Hilferty above (within 0.1 % there)
static double poisson_upper95(unsigned long long k)
{
    if (k > 100) {
        double n = (double)k + 1, z = 1.6448536;
        return n * pow(1 - 1 / (9 * n) + z * sqrt(1 / (9 * n)), 3);
    }
    double lo = (double)k, hi = (double)k + 10 * sqrt((double)k + 1) + 10;
    for (int it = 0; it < 100; it++) {
        double l = (lo + hi) / 2, p = 0;
        for (unsigned long long i = 0; i <= k; i++) p += exp(-l + (double)i * log(l) - lgamma((double)i + 1));
        if (p > 0.05) lo = l; else hi = l;
    }
    return (lo + hi) / 2;
}

// the line's bit rate of a Link Status: speed x width, 10 bits a symbol
// (8b/10b, 2.5 and 5 GT/s); 0 with no link
static double line_bps(uint16_t ls)
{
    static const double GTS[] = {0, 2.5e9, 5.0e9, 8.0e9, 16.0e9};
    int                 s = ls & 0x0F, w = (ls >> 4) & 0x3F;
    return (s < 1 || s > 4) ? 0 : GTS[s] * w;
}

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

// a counter's growth since the last read. Revision 2: mod 2^32; a step of
// 2^31 or more (over a minute of an event every clock) is a clear (PERST#, a
// new bitstream, a setpci): then all it holds is new. Revision 1: a counter
// that went down was cleared
static uint32_t cnt_step(uint32_t v, uint32_t last)
{
    if (ep_cnt_rev >= 2) return (uint32_t)(v - last) < 0x80000000u ? v - last : v;
    return v >= last ? v - last : v;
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
    // the EP's link counters: their growth, and the time and bits it covers
    uint32_t v[N_CNT];
    uint16_t ls = link_status();
    if (ep_cnt && !read_counters(v)) {
        double t = now_s();
        for (int i = 0; i < N_CNT; i++) {
            p->cnt[i] += cnt_valid ? cnt_step(v[i], cnt_last[i]) : v[i];
            p->cnt_sat[i] |= ep_cnt_rev == 1 && v[i] == 255;
            cnt_last[i] = v[i];
        }
        if (cnt_valid) {
            double bps = rp_pcie_cap ? line_bps(ls) : 2.5e9;
            p->rate_guessed |= !rp_pcie_cap;
            if (bps > 0) p->ls = ls;
            p->cnt_s += t - cnt_t_last;
            p->bits += (t - cnt_t_last) * bps;
        }
        cnt_t_last = t;
        cnt_valid  = 1;
    }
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
        for (int i = 0; i < N_CNT; i++) printf("%s %s %llu%s", i ? "," : "", CNT[i], p->cnt[i], p->cnt_sat[i] ? "+" : "");
        printf("\n");
    }
    if (ep_cnt_rev >= 2 && p->bits > 0) {
        unsigned long long k = p->cnt[CNT_CODE] + p->cnt[CNT_DISP];
        printf("         EP RX: %.3g bits in %.0f s (%.1f GT/s x%d%s, 10 bits a symbol), %llu code + disparity"
               " errors: BER < %.2g (95 %%; a word counts once)\n",
               p->bits, p->cnt_s, p->rate_guessed ? 2.5 : line_bps((uint16_t)((p->ls & 0x0F) | 0x10)) / 1e9,
               p->rate_guessed ? 1 : (p->ls >> 4) & 0x3F, p->rate_guessed ? ", no Link Status: assumed" : "", k,
               poisson_upper95(k) / p->bits);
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
    while ((o = getopt(argc, argv, "d:b:i:t:n:m:g:ce:")) != -1) {
        switch (o) {
            case 'd': snprintf(ep_bdf, sizeof ep_bdf, "%s", optarg); break;
            case 'b': bar_n = atoi(optarg); break;
            case 'i': idle_s = atoi(optarg); break;
            case 't': traffic_s = atoi(optarg); break;
            case 'n': n = atoi(optarg); break;
            case 'm': m = atoi(optarg); break;
            case 'g': gap_us = atoi(optarg); break;
            case 'c': only_cnt = 1; break;
            case 'e': if (sscanf(optarg, "%d:%d", &inj_mode, &inj_every) < 1) inj_mode = -1; break;
            default: fprintf(stderr, "usage: %s [-d BDF] [-b 0|2] [-i S] [-t S] [-n N] [-m N] [-g US] [-c] [-e MODE[:N]]\n", argv[0]); return 2;
        }
    }
    if (inj_mode < 0 || inj_mode > 2 || inj_every < 1 || inj_every > 65535) {
        fprintf(stderr, "-e: MODE 1 (LCRC bit) or 2 (invalid 8b/10b code), N 1 to 65535: one TLP in N\n");
        return 2;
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
        uint32_t v[N_CNT];
        if (!ep_cnt || read_counters(v)) {
            fprintf(stderr, "EP %s: no link counters (run as root; an older bitstream has none)\n", ep_bdf);
            return 2;
        }
        if (ep_cnt_rev == 1) fprintf(stderr, "revision 1 (an older bitstream): 8 bits, they stop at 255\n");
        for (int i = 0; i < N_CNT; i++) {
            if (ep_cnt_rev >= 2) printf("%-18s %10u\n", CNT[i], v[i]);
            else printf("%-18s %3u%s\n", CNT[i], v[i], v[i] == 255 ? " or more" : "");
        }
        if (ep_cnt_rev >= 3) {
            uint32_t w = cfg_rd(ep_cfg, ep_cnt + INJ_CTL, 4);
            printf("%-18s %10u (mode %u, one TLP in %u)\n", "TLPs corrupted", cfg_rd(ep_cfg, ep_cnt + INJ_CNT, 4), w & 3,
                   w >> 16);
        }
        return 0;
    }
    if (inj_mode && ep_cnt_rev < 3) {
        fprintf(stderr, "-e: EP %s has no error injection (a bitstream built with PLUS_ERR_INJ = 1 has)\n", ep_bdf);
        return 2;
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
    struct phase idle = {.name = "idle"}, inj = {.name = "inject"}, traffic = {.name = "traffic"};
    tick(&idle, &ls);                                     // what came before: cleared, or the counters' start
    idle = (struct phase){.name = "idle"};
    const uint32_t IDLE_MARK = 0x1D1E0000u | (uint32_t)(getpid() & 0xFFFF);
    bar[2] = IDLE_MARK;                                   // word 2: the traffic phase uses words 0 and 1 last
    for (int s = 0; s < idle_s; s++) {
        check(&idle, bar[2], IDLE_MARK);
        sleep(1);
        tick(&idle, &ls);
    }
    // -e: the EP corrupts one TLP in N it sends, while the host reads, a read
    // a millisecond (each answered by a CplD); then off, and a second more for
    // the last Naks and the AER. The count of TLPs corrupted, taken mod 2^32
    uint32_t made = 0;
    if (inj_mode) {
        uint32_t c0 = cfg_rd(ep_cfg, ep_cnt + INJ_CNT, 4), w = ((uint32_t)inj_every << 16) | (uint32_t)inj_mode, v = 0;
        if (pwrite(ep_cfg, &w, 4, ep_cnt + INJ_CTL) != 4) perror("error injection on");
        const uint32_t INJ_MARK = 0x13700000u | (uint32_t)(getpid() & 0xFFFF);
        bar[3] = INJ_MARK;
        for (double t_end = now_s() + traffic_s, next = now_s() + 1; now_s() < t_end;) {
            check(&inj, bar[3], INJ_MARK);
            usleep(1000);
            if (now_s() >= next) {
                tick(&inj, &ls);
                next += 1.0;
            }
        }
        if (pwrite(ep_cfg, &v, 4, ep_cnt + INJ_CTL) != 4) perror("error injection off");
        sleep(1);
        tick(&inj, &ls);
        made = cfg_rd(ep_cfg, ep_cnt + INJ_CNT, 4) - c0;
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
    if (inj_mode) report(&inj);
    report(&traffic);
    int fail = 0;
    if (idle.drops + inj.drops + traffic.drops) fail = printf("FAIL: the link went down\n");
    if (idle.retrains + inj.retrains + traffic.retrains) fail = printf("FAIL: the link retrained\n");
    if (idle.uncor + inj.uncor + traffic.uncor) fail = printf("FAIL: uncorrectable errors at the root port\n");
    if (idle.mismatches + inj.mismatches + traffic.mismatches) fail = printf("FAIL: reads came back wrong\n");
    if (ep_cnt_rev >= 2) {
        for (int i = 0; i < N_CNT; i++) {
            // the inject phase's Naks received are the ones asked for (judged below)
            if (idle.cnt[i] + traffic.cnt[i] + (i == CNT_NAK_RCVD ? 0 : inj.cnt[i])) {
                fail = printf("FAIL: the EP counted %s\n", CNT[i]);
            }
        }
    } else if (ep_cnt) {
        printf("note: link counters revision 1 (an older bitstream: 8 bits, stop at 255): not judged, no BER\n");
    }
    // -e: every TLP corrupted is one Nak the EP received, and one error the
    // root port counted: a bad TLP (mode 1) or a receiver error (mode 2)
    int counted = 0;
    if (inj_mode) {
        int rp_got = inj.cor[inj_mode == 1 ? COR_BADTLP : COR_RXERR];
        printf("inject   mode %d (%s), one TLP in %d: the EP corrupted %u; Naks it received %llu; the root port counted"
               " %d %s (%s)\n", inj_mode, inj_mode == 1 ? "LCRC bit" : "invalid 8b/10b code", inj_every, made,
               inj.cnt[CNT_NAK_RCVD], rp_got, COR[inj_mode == 1 ? COR_BADTLP : COR_RXERR].name,
               aer_sysfs ? "AER driver's counts" : rp_aer_cap ? "seconds with it set" : "no AER");
        if (made == 0) fail = printf("FAIL: the EP corrupted no TLP\n");
        if (inj.cnt[CNT_NAK_RCVD] != made) fail = printf("FAIL: the EP's Naks received differ from the TLPs it corrupted\n");
        if ((unsigned)rp_got != made) fail = printf("FAIL: the root port did not count each corrupted TLP\n");
        counted = made && (unsigned)rp_got == made;
    }
    // the clean phase: what the root port counted is the line's, EP -> host
    if (inj_mode && traffic.bits > 0) {
        unsigned long long k = (unsigned long long)traffic.cor[COR_RXERR] + traffic.cor[COR_BADTLP] + traffic.cor[COR_BADDLLP];
        printf("         host RX (EP -> root port, injection off): %.3g bits in %.0f s, %llu receiver errors + bad TLPs +"
               " bad DLLPs at the root port: BER < %.2g (95 %%; %s)\n", traffic.bits, traffic.cnt_s, k,
               poisson_upper95(k) / traffic.bits,
               counted ? "the root port shown to count each one" : "NOT a bound: the root port's counting not shown");
    }
    if (idle.checked + inj.checked + traffic.checked == 0) fail = printf("FAIL: no read was checked (-i 0 and -t 0?)\n");
    if (!fail) printf("PASS\n");
    return fail ? 1 : 0;
}

// -----------------------------------------------------------------------------
// Project:     openCologne-PCIE
// Description: NLnet-sponsored open-source implementation
// Version:     1.0
// Date:        Dec 15, 2026
// -----------------------------------------------------------------------------
