// Platform primitives bound at the FFI boundary.
//
// Ownership rules (the boundary contract, keep in sync with posix_ffi.mbt):
// - every MoonBit object parameter is #borrow: used only during the call,
//   never stored, so no decref needed on the C side;
// - Bytes arriving from MoonBit are NUL-terminated by the runtime, so they
//   can be handed to posix path APIs directly;
// - no MoonBit objects are ever returned; errors travel as errno ints.
#include <moonbit.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>
#include <time.h>

// Create or truncate `path` with exactly `mode` permissions and write
// `len` bytes from `content`, then close. The file never exists with
// looser permissions than requested — there is no chmod-after window.
// Returns 0 on success, errno otherwise (with the fd closed).
MOONBIT_FFI_EXPORT
int32_t wei_write_file_private(moonbit_bytes_t path, moonbit_bytes_t content, int32_t mode) {
  int fd = open((const char *)path, O_WRONLY | O_CREAT | O_TRUNC, (mode_t)mode);
  if (fd < 0) return errno;
  int32_t len = Moonbit_array_length(content);
  int32_t written = 0;
  while (written < len) {
    ssize_t n = write(fd, content + written, len - written);
    if (n < 0) {
      int e = errno;
      close(fd);
      return e;
    }
    written += (int32_t)n;
  }
  if (close(fd) < 0) return errno;
  return 0;
}

// Permission bits of `path` (st_mode & 0777), or negative errno.
// Exists because credential hygiene is enforced, not assumed: like ssh,
// we check the file's permissions every time it is read, and repair.
MOONBIT_FFI_EXPORT
int32_t wei_stat_mode(moonbit_bytes_t path) {
  struct stat st;
  if (stat((const char *)path, &st) < 0) return -errno;
  return (int32_t)(st.st_mode & 0777);
}

// Set exact permission bits. Returns 0 or errno.
MOONBIT_FFI_EXPORT
int32_t wei_chmod(moonbit_bytes_t path, int32_t mode) {
  if (chmod((const char *)path, (mode_t)mode) < 0) return errno;
  return 0;
}

// Wall clock in unix epoch milliseconds. Exists because there is no
// portable "now" in the MoonBit library ecosystem — and the journal
// architecture depends on real timestamps at runtime (while tests
// inject their own clock, production needs a truthful one).
MOONBIT_FFI_EXPORT
int64_t wei_now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
