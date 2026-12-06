#ifndef WEI_IOS_COMPAT_SYS_VNODE_H
#define WEI_IOS_COMPAT_SYS_VNODE_H

#include <stdint.h>

/* The iOS SDK does not publish sys/vnode.h, but getattrlist still reports the
 * same public vnode object type values as macOS. MoonBit only needs enum vtype;
 * keep this shim intentionally narrow rather than importing the kernel header. */
enum vtype {
  VNON,
  VREG,
  VDIR,
  VBLK,
  VCHR,
  VLNK,
  VSOCK,
  VFIFO,
  VBAD,
  VSTR,
  VCPLX
};

#endif
