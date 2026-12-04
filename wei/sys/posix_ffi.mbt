///|
/// Raw FFI declarations — private to this package. Business code uses
/// the safe wrappers in posix.mbt; nobody else sees these.
#borrow(path, content)
extern "c" fn ffi_write_file_private(
  path : Bytes,
  content : Bytes,
  mode : Int32,
) -> Int32 = "wei_write_file_private"

///|
#borrow(path)
extern "c" fn ffi_stat_mode(path : Bytes) -> Int32 = "wei_stat_mode"

///|
#borrow(path)
extern "c" fn ffi_chmod(path : Bytes, mode : Int32) -> Int32 = "wei_chmod"

///|
extern "c" fn ffi_now_ms() -> Int64 = "wei_now_ms"
