/*
 * ginkgo-fbstream — guest-side frame/input bridge for the host VNC server.
 *
 * Runs inside Android (static aarch64 Linux binary, launched by init from the
 * debug vendor overlay). Repeatedly invokes /system/bin/screencap (raw RGBA),
 * converts the frame to RGB565, and publishes it on a raw virtio-blk disk with
 * a double-buffered header so the host VNC server can read complete frames.
 * Meanwhile it polls a second raw virtio-blk disk (O_DIRECT) for input commands
 * written by the host VNC server and injects taps/swipes/keys via /system/bin/input.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define FB_HDR_SZ 4096u
#define FB_SLOT_SZ (2u * 1024u * 1024u)
#define FB_MAGIC "GKF1"
#define IN_MAGIC "GKI1"

struct fb_header {
    char magic[4];
    uint32_t version;
    uint32_t seq;
    uint32_t w;
    uint32_t h;
    uint32_t fmt;   /* 1 = RGB565 little-endian */
    uint32_t len;
    uint32_t slot;
};

struct in_header {
    char magic[4];
    uint32_t seq;
    uint32_t type; /* 1 tap(x,y), 2 swipe(x1,y1,x2,y2), 3 key(code) */
    int32_t a, b, c, d;
};

static volatile sig_atomic_t g_stop = 0;
static int g_log_fd = -1;
static const char *g_log_path = "/data/ginkgo-debug/fbstream.log";

static void on_term(int sig) { (void)sig; g_stop = 1; }

static void logmsg(const char *fmt, ...) {
    if (g_log_fd < 0) return;
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    struct stat st;
    if (fstat(g_log_fd, &st) == 0 && st.st_size > 131072) {
        ftruncate(g_log_fd, 0);
        lseek(g_log_fd, 0, SEEK_SET);
    }
    write(g_log_fd, buf, (size_t)n);
}

static void sleep_ms(int ms) {
    struct timespec ts = { ms / 1000, (long)(ms % 1000) * 1000000L };
    nanosleep(&ts, NULL);
}

static void spawn_input(uint32_t type, int a, int b, int c, int d) {
    char s1[32], s2[32], s3[32], s4[32], s5[32];
    snprintf(s1, sizeof(s1), "%d", a);
    snprintf(s2, sizeof(s2), "%d", b);
    snprintf(s3, sizeof(s3), "%d", c);
    snprintf(s4, sizeof(s4), "%d", d);
    snprintf(s5, sizeof(s5), "200");
    pid_t pid = fork();
    if (pid == 0) {
        setenv("PATH", "/system/bin:/vendor/bin:/bin", 1);
        setenv("ANDROID_ROOT", "/system", 1);
        setenv("ANDROID_DATA", "/data", 1);
        if (g_log_fd >= 0) {
            dup2(g_log_fd, STDOUT_FILENO);
            dup2(g_log_fd, STDERR_FILENO);
        }
        if (type == 1) {
            execl("/system/bin/cmd", "cmd", "input", "tap", s1, s2, (char *)NULL);
        } else if (type == 2) {
            execl("/system/bin/cmd", "cmd", "input", "swipe", s1, s2, s3, s4, s5, (char *)NULL);
        } else if (type == 3) {
            execl("/system/bin/cmd", "cmd", "input", "keyevent", s1, (char *)NULL);
        }
        _exit(127);
    }
}

static int g_in_fd = -1;
static uint32_t g_last_in_seq = 0;

static void poll_input(void) {
    if (g_in_fd < 0) return;
    unsigned char *buf = NULL;
    if (posix_memalign((void **)&buf, 4096, 4096) != 0 || !buf) return;
    ssize_t n = pread(g_in_fd, buf, 4096, 0);
    if (n >= (ssize_t)sizeof(struct in_header)) {
        const struct in_header *h = (const struct in_header *)buf;
        if (memcmp(h->magic, IN_MAGIC, 4) == 0 && h->seq != 0 && h->seq != g_last_in_seq) {
            g_last_in_seq = h->seq;
            logmsg("input seq=%u type=%u args=(%d,%d,%d,%d)\n",
                   h->seq, h->type, h->a, h->b, h->c, h->d);
            spawn_input(h->type, h->a, h->b, h->c, h->d);
        }
    }
    free(buf);
}

/* Read exactly len bytes from fd, polling input while waiting. */
static int read_full_io(int fd, unsigned char *dst, size_t len, int notify_input) {
    size_t got = 0;
    while (got < len) {
        if (notify_input) poll_input();
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, notify_input ? 150 : 1000);
        if (pr < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (pr == 0) {
            if (g_stop) return -1;
            continue;
        }
        ssize_t n = read(fd, dst + got, len - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        got += (size_t)n;
    }
    return 0;
}

static int capture_once(uint32_t *out_w, uint32_t *out_h,
                        unsigned char **out_rgb565, uint32_t *out_len) {
    int p[2];
    if (pipe(p) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) {
        close(p[0]); close(p[1]);
        return -1;
    }
    if (pid == 0) {
        close(p[0]);
        dup2(p[1], STDOUT_FILENO);
        close(p[1]);
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) { dup2(devnull, STDERR_FILENO); close(devnull); }
        setenv("PATH", "/system/bin:/vendor/bin:/bin", 1);
        execl("/system/bin/screencap", "screencap", (char *)NULL);
        _exit(127);
    }
    close(p[1]);

    uint32_t hdr[4];
    int rc = read_full_io(p[0], (unsigned char *)hdr, sizeof(hdr), 1);
    uint32_t w = hdr[0], h = hdr[1], fmt = hdr[2];
    if (rc != 0 || w == 0 || h == 0 || w > 2048 || h > 4096) {
        rc = -1;
        goto done;
    }
    if (fmt == 1 || fmt == 2) { /* RGBA_8888 / RGBX_8888 */
        size_t row = (size_t)w * 4;
        size_t total = row * h;
        unsigned char *raw = malloc(total);
        if (!raw) { rc = -1; goto done; }
        if (read_full_io(p[0], raw, total, 1) != 0) {
            free(raw); rc = -1; goto done;
        }
        uint32_t len = w * h * 2;
        unsigned char *rgb565 = malloc(len);
        if (!rgb565) { free(raw); rc = -1; goto done; }
        uint16_t *o = (uint16_t *)rgb565;
        for (uint32_t y = 0; y < h; y++) {
            const unsigned char *src = raw + (size_t)y * row;
            for (uint32_t x = 0; x < w; x++) {
                unsigned char r = src[x * 4 + 0];
                unsigned char g = src[x * 4 + 1];
                unsigned char b = src[x * 4 + 2];
                o[(size_t)y * w + x] = (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
            }
        }
        free(raw);
        *out_w = w; *out_h = h; *out_rgb565 = rgb565; *out_len = len;
        rc = 0;
        goto done;
    } else if (fmt == 4) { /* RGB_565 */
        size_t total = (size_t)w * h * 2;
        unsigned char *rgb565 = malloc(total);
        if (!rgb565) { rc = -1; goto done; }
        if (read_full_io(p[0], rgb565, total, 1) != 0) {
            free(rgb565); rc = -1; goto done;
        }
        *out_w = w; *out_h = h; *out_rgb565 = rgb565; *out_len = (uint32_t)total;
        rc = 0;
        goto done;
    }
    logmsg("unsupported screencap pixel format %u (%ux%u)\n", fmt, w, h);
    rc = -1;

done:
    close(p[0]);
    if (pid > 0) {
        /* We already read the complete raw frame; do not wait for screencap's
         * slow teardown (or its occasional hang) — kill it right away. */
        kill(pid, SIGKILL);
    }
    return rc;
}

int main(int argc, char **argv) {
    const char *fb_path = argc > 1 ? argv[1] : "/dev/block/vdb";
    const char *in_path = argc > 2 ? argv[2] : "/dev/block/vda";
    signal(SIGTERM, on_term);
    signal(SIGINT, on_term);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_IGN);

    mkdir("/data/ginkgo-debug", 0755);
    g_log_fd = open(g_log_path, O_WRONLY | O_CREAT | O_APPEND, 0644);

    struct stat st;
    for (int i = 0; i < 600 && g_stop == 0; i++) {
        if (stat(fb_path, &st) == 0 && stat(in_path, &st) == 0) break;
        sleep_ms(200);
    }

    int fb_fd = open(fb_path, O_RDWR);
    if (fb_fd < 0) {
        logmsg("open %s failed: %s\n", fb_path, strerror(errno));
        return 1;
    }
    g_in_fd = open(in_path, O_RDONLY | O_DIRECT);
    if (g_in_fd < 0) {
        logmsg("open %s O_DIRECT failed: %s (continuing without input)\n", in_path, strerror(errno));
        g_in_fd = open(in_path, O_RDONLY);
    }
    logmsg("fbstream started fb=%s input=%s\n", fb_path, in_path);
    /* Wait until the post-boot setup script has applied the 360x640 UI size. */
    while (!g_stop && access("/data/ginkgo-debug/vnc-mode", F_OK) != 0) {
        sleep_ms(500);
    }
    logmsg("fbstream vnc-mode marker seen\n");

    uint32_t seq = 0;
    while (!g_stop) {
        poll_input();
        struct timespec t0, t1;
        clock_gettime(CLOCK_MONOTONIC, &t0);
        uint32_t w = 0, h = 0, len = 0;
        unsigned char *px = NULL;
        int rc = capture_once(&w, &h, &px, &len);
        clock_gettime(CLOCK_MONOTONIC, &t1);
        double elapsed = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
        if (rc != 0) {
            logmsg("capture failed rc=%d elapsed=%.1fs\n", rc, elapsed);
            sleep_ms(1000);
            continue;
        }
        if (len > FB_SLOT_SZ) {
            logmsg("frame too large %u\n", len);
            free(px);
            continue;
        }
        seq++;
        uint32_t slot = seq & 1u;
        off_t payload_off = (off_t)FB_HDR_SZ + (off_t)slot * FB_SLOT_SZ;
        if (pwrite(fb_fd, px, len, payload_off) != (ssize_t)len) {
            logmsg("payload write failed: %s\n", strerror(errno));
            free(px);
            sleep_ms(1000);
            continue;
        }
        fsync(fb_fd);
        struct fb_header fh;
        memset(&fh, 0, sizeof(fh));
        memcpy(fh.magic, FB_MAGIC, 4);
        fh.version = 1;
        fh.seq = seq;
        fh.w = w;
        fh.h = h;
        fh.fmt = 1;
        fh.len = len;
        fh.slot = slot;
        unsigned char hdrbuf[FB_HDR_SZ];
        memset(hdrbuf, 0, sizeof(hdrbuf));
        memcpy(hdrbuf, &fh, sizeof(fh));
        if (pwrite(fb_fd, hdrbuf, sizeof(hdrbuf), 0) != (ssize_t)sizeof(hdrbuf)) {
            logmsg("header write failed: %s\n", strerror(errno));
            free(px);
            sleep_ms(1000);
            continue;
        }
        fsync(fb_fd);
        logmsg("frame seq=%u %ux%u len=%u elapsed=%.1fs\n", seq, w, h, len, elapsed);
        poll_input();
        free(px);
    }
    close(fb_fd);
    if (g_in_fd >= 0) close(g_in_fd);
    if (g_log_fd >= 0) close(g_log_fd);
    return 0;
}
