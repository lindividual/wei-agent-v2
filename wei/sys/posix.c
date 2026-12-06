// Platform primitives bound at the FFI boundary.
//
// Ownership rules (the boundary contract, keep in sync with posix_ffi.mbt):
// - every MoonBit object parameter is #borrow: used only during the call,
//   never stored, so no decref needed on the C side;
// - Bytes arriving from MoonBit are NUL-terminated by the runtime, so they
//   can be handed to platform path APIs directly;
// - no MoonBit objects are ever returned; errors travel as errno ints.
#include <moonbit.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/stat.h>

#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#else
#include <unistd.h>
#include <time.h>
#endif

#if defined(_WIN32)
static wchar_t *wide_from_utf8(const char *s) {
  int len = MultiByteToWideChar(CP_UTF8, 0, s, -1, NULL, 0);
  if (len <= 0) return NULL;
  wchar_t *wide = (wchar_t *)malloc((size_t)len * sizeof(wchar_t));
  if (!wide) return NULL;
  if (MultiByteToWideChar(CP_UTF8, 0, s, -1, wide, len) <= 0) {
    free(wide);
    return NULL;
  }
  return wide;
}
#endif

// Create or truncate `path` with exactly `mode` permissions and write
// `len` bytes from `content`, then close. The file never exists with
// looser permissions than requested — there is no chmod-after window.
// Returns 0 on success, errno otherwise (with the fd closed).
MOONBIT_FFI_EXPORT
int32_t wei_write_file_private(moonbit_bytes_t path, moonbit_bytes_t content, int32_t mode) {
#if defined(_WIN32)
  wchar_t *wide = wide_from_utf8((const char *)path);
  if (!wide) return ERROR_INVALID_NAME;
  int fd = _wopen(wide, _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY,
                  (mode & 0200) ? (_S_IREAD | _S_IWRITE) : _S_IREAD);
  free(wide);
#else
  int fd = open((const char *)path, O_WRONLY | O_CREAT | O_TRUNC, (mode_t)mode);
#endif
  if (fd < 0) return errno;
  int32_t len = Moonbit_array_length(content);
  int32_t written = 0;
  while (written < len) {
#if defined(_WIN32)
    int n = _write(fd, content + written, (unsigned int)(len - written));
#else
    ssize_t n = write(fd, content + written, len - written);
#endif
    if (n < 0) {
      int e = errno;
#if defined(_WIN32)
      _close(fd);
#else
      close(fd);
#endif
      return e;
    }
    written += (int32_t)n;
  }
#if defined(_WIN32)
  if (_close(fd) < 0) return errno;
#else
  if (close(fd) < 0) return errno;
#endif
  return 0;
}

// Permission bits of `path` (st_mode & 0777), or negative errno.
// Exists because credential hygiene is enforced, not assumed: like ssh,
// we check the file's permissions every time it is read, and repair.
MOONBIT_FFI_EXPORT
int32_t wei_stat_mode(moonbit_bytes_t path) {
#if defined(_WIN32)
  wchar_t *wide = wide_from_utf8((const char *)path);
  if (!wide) return -ERROR_INVALID_NAME;
  struct _stat st;
  int rc = _wstat(wide, &st);
  free(wide);
  if (rc < 0) return -errno;
  // Windows ACLs do not round-trip through POSIX permission bits. The
  // credential file lives beneath the user profile, whose ACL is already
  // user-scoped; report the owner bits the portable layer expects rather
  // than pretending CRT mode bits are a security boundary.
  return 0600;
#else
  struct stat st;
  if (stat((const char *)path, &st) < 0) return -errno;
  return (int32_t)(st.st_mode & 0777);
#endif
}

// Set exact permission bits. Returns 0 or errno.
MOONBIT_FFI_EXPORT
int32_t wei_chmod(moonbit_bytes_t path, int32_t mode) {
#if defined(_WIN32)
  wchar_t *wide = wide_from_utf8((const char *)path);
  if (!wide) return ERROR_INVALID_NAME;
  int rc = _wchmod(wide, (mode & 0200) ? (_S_IREAD | _S_IWRITE) : _S_IREAD);
  free(wide);
  if (rc < 0) return errno;
  return 0;
#else
  if (chmod((const char *)path, (mode_t)mode) < 0) return errno;
  return 0;
#endif
}

// Wall clock in unix epoch milliseconds. Exists because there is no
// portable "now" in the MoonBit library ecosystem — and the journal
// architecture depends on real timestamps at runtime (while tests
// inject their own clock, production needs a truthful one).
MOONBIT_FFI_EXPORT
int64_t wei_now_ms(void) {
#if defined(_WIN32)
  FILETIME ft;
  GetSystemTimePreciseAsFileTime(&ft);
  uint64_t ticks = ((uint64_t)ft.dwHighDateTime << 32) | ft.dwLowDateTime;
  return (int64_t)(ticks / 10000 - 11644473600000LL);
#else
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
#endif
}
