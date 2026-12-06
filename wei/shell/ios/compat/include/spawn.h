#ifndef WEI_IOS_COMPAT_SPAWN_H
#define WEI_IOS_COMPAT_SPAWN_H

/* posix_spawn_file_actions_addchdir_np is present in Apple libSystem but marked
 * unavailable on iOS. The build wrapper rewrites MoonBit's references to
 * wei_ios_posix_spawn_file_actions_addchdir_np; hide the unavailable system
 * declaration while including the real spawn.h, then declare the shim. */
#pragma push_macro("posix_spawn_file_actions_addchdir_np")
#undef posix_spawn_file_actions_addchdir_np
#include_next <spawn.h>
#pragma pop_macro("posix_spawn_file_actions_addchdir_np")

int wei_ios_posix_spawn_file_actions_addchdir_np(
  posix_spawn_file_actions_t *file_actions,
  const char *path
);

#endif
