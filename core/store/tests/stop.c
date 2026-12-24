/* Loaded into the test's child process. It stops the process dead at its Nth
 * call that changes a file, or halfway through that write. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/types.h>
#include <unistd.h>

static long left = -1;
static int half;

__attribute__((constructor)) static void start(void) {
	const char *n = getenv("STOP_AT"), *h = getenv("STOP_HALFWAY");
	left = n ? atol(n) : -1;
	half = h && *h == '1';
}

/* True when this is the call to stop at. Terminals and pipes don't count. */
static int now(int fd) {
	if (left < 0 || (fd >= 0 && fd < 3)) return 0;
	return left-- == 0;
}

#define REAL(name) ((__typeof__(&name))dlsym(RTLD_NEXT, #name))

ssize_t write(int fd, const void *b, size_t n) {
	if (now(fd)) { if (half) REAL(write)(fd, b, n / 2); _exit(99); }
	return REAL(write)(fd, b, n);
}
ssize_t pwrite64(int fd, const void *b, size_t n, off64_t at) {
	if (now(fd)) { if (half) REAL(pwrite64)(fd, b, n / 2, at); _exit(99); }
	return REAL(pwrite64)(fd, b, n, at);
}
ssize_t pwrite(int fd, const void *b, size_t n, off_t at) {
	if (now(fd)) { if (half) REAL(pwrite)(fd, b, n / 2, at); _exit(99); }
	return REAL(pwrite)(fd, b, n, at);
}
int fsync(int fd) { if (now(fd)) _exit(99); return REAL(fsync)(fd); }
int fdatasync(int fd) { if (now(fd)) _exit(99); return REAL(fdatasync)(fd); }
int ftruncate(int fd, off_t n) { if (now(fd)) _exit(99); return REAL(ftruncate)(fd, n); }
int ftruncate64(int fd, off64_t n) { if (now(fd)) _exit(99); return REAL(ftruncate64)(fd, n); }
int unlink(const char *p) { if (now(-1)) _exit(99); return REAL(unlink)(p); }
