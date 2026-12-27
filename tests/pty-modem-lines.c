/* LD_PRELOAD shim for the K+DCAN test: ptys lack the modem-control ioctls that
 * Wine needs to open a COM port, so emulate them where the kernel refuses. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <linux/serial.h>
#include <stdarg.h>
#include <string.h>
#include <sys/ioctl.h>

int ioctl(int fd, unsigned long request, ...)
{
    static int (*real_ioctl)(int, unsigned long, ...);
    va_list args;
    void *arg;
    int result;

    va_start(args, request);
    arg = va_arg(args, void *);
    va_end(args);

    if (!real_ioctl)
        real_ioctl = (int (*)(int, unsigned long, ...))dlsym(RTLD_NEXT, "ioctl");
    result = real_ioctl(fd, request, arg);
    if (result != -1 || (errno != ENOTTY && errno != EINVAL))
        return result;

    switch (request) {
    case TIOCMGET:
        *(int *)arg = TIOCM_CTS | TIOCM_DSR | TIOCM_CAR; /* DSR: ignition on */
        return 0;
    case TIOCGICOUNT:
        memset(arg, 0, sizeof(struct serial_icounter_struct));
        return 0;
    case TIOCMSET:
    case TIOCMBIS:
    case TIOCMBIC:
        return 0;
    }
    return result;
}
