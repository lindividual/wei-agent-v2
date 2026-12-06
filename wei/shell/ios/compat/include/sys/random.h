#ifndef WEI_IOS_COMPAT_SYS_RANDOM_H
#define WEI_IOS_COMPAT_SYS_RANDOM_H

#include <stddef.h>

/* iOS exposes getentropy in libSystem but omits the macOS sys/random.h umbrella
 * header used by the MoonBit runtime. */
int getentropy(void *buffer, size_t size);

#endif
