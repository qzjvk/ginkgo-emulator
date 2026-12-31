/* Minimal static /system/bin/init for QEMU ginkgo second-stage bring-up.
 * Writes a marker to the PL011 console and /dev/kmsg, then sleeps. */
#define _GNU_SOURCE
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>

int main(void)
{
    const char *msg = "\nGINKGO-MINI: /system/bin/init SECOND-STAGE RUNNING from mounted /system\n";
    int fd = open("/dev/ttyAMA0", O_WRONLY | O_NOCTTY);
    if (fd < 0)
        fd = open("/dev/console", O_WRONLY | O_NOCTTY);
    if (fd >= 0)
        dprintf(fd, "%s", msg);
    int k = open("/dev/kmsg", O_WRONLY | O_NOCTTY);
    if (k >= 0)
        dprintf(k, "<6>GINKGO-MINI: second-stage init running from mounted /system\n");
    sleep(30);
    return 0;
}
