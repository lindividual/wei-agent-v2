///|
/// Platform primitives, safe surface. Every function here documents
/// why it cannot be expressed with portable library APIs.

///|
#derive(Show)
pub(all) suberror PosixError {
  WriteFailed(path~ : String, errno~ : Int32)
  StatFailed(path~ : String, errno~ : Int32)
  ChmodFailed(path~ : String, errno~ : Int32)
}

///|
fn path_bytes(path : String) -> Bytes {
  @encoding.encode(UTF8, path)
}

///|
/// Write `content` to `path` with owner-only permissions (0600),
/// applied at creation time — the file never exists in a looser
/// state. x/fs has no permission control, and chmod-after-write
/// leaves a window where the secret is world-readable; that window
/// is exactly what credential storage must not have.
pub fn write_file_private(
  path : String,
  content : Bytes,
) -> Unit raise PosixError {
  let errno = ffi_write_file_private(path_bytes(path), content, 0o600)
  if errno != 0 {
    raise WriteFailed(path~, errno~)
  }
}

///|
/// Permission bits of `path` (the low 9 bits, e.g. 0o600).
pub fn stat_mode(path : String) -> Int32 raise PosixError {
  let mode = ffi_stat_mode(path_bytes(path))
  if mode < 0 {
    raise StatFailed(path~, errno=-mode)
  }
  mode
}

///|
/// Repair permissions on an existing file. Used when loading credentials:
/// a file that drifted loose is tightened on sight, the way ssh treats
/// key files — hygiene is enforced continuously, not just at creation.
pub fn chmod_private(path : String) -> Unit raise PosixError {
  let errno = ffi_chmod(path_bytes(path), 0o600)
  if errno != 0 {
    raise ChmodFailed(path~, errno~)
  }
}

///|
/// Wall clock as unix epoch milliseconds. The kernel never calls this
/// directly — a clock is injected everywhere — but production wiring
/// needs a truthful source, and tests need run-unique ids.
pub fn now_ms() -> Int64 {
  ffi_now_ms()
}

///|
fn nonempty_env(name : String) -> String? {
  match @env.get_env_var(name) {
    Some(value) => if value.length() > 0 { Some(value) } else { None }
    None => None
  }
}

///|
/// Per-user temporary directory. Tests and disposable workspaces use this
/// rather than hard-coding POSIX `/tmp`; Windows accepts forward slashes
/// in the paths joined onto this root.
pub fn temp_dir() -> String {
  match nonempty_env("TEMP") {
    Some(value) => value
    None =>
      match nonempty_env("TMP") {
        Some(value) => value
        None => "/tmp"
      }
  }
}
