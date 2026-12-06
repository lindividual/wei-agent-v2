#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <spawn.h>
#include <string.h>

typedef int (*addchdir_fn)(posix_spawn_file_actions_t *, const char *);

static addchdir_fn real_addchdir;
static pthread_once_t addchdir_once = PTHREAD_ONCE_INIT;

static void resolve_addchdir(void) {
  real_addchdir = (addchdir_fn)dlsym(
    RTLD_DEFAULT,
    "posix_spawn_file_actions_addchdir_np"
  );
}

int wei_ios_posix_spawn_file_actions_addchdir_np(
  posix_spawn_file_actions_t *file_actions,
  const char *path
) {
  pthread_once(&addchdir_once, resolve_addchdir);
  if (!real_addchdir) return ENOSYS;
  return real_addchdir(file_actions, path);
}

void *wei_ios_dlopen(const char *path, int mode) {
  if (path &&
      (!strcmp(path, "/usr/lib/libssl.48.dylib") ||
       !strcmp(path, "/usr/lib/libssl.46.dylib"))) {
    path = "@executable_path/ssl";
  }
  return dlopen(path, mode);
}
