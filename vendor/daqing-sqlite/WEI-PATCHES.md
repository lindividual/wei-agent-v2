# Wei vendored patches

This is a vendored copy of `daqing/sqlite` 0.4.0 (MIT), kept in the workspace
so Wei can carry a critical native FFI correctness fix before upstreaming it.

## Patches

- `sqlite_native.mbt`: declare `Sqlite3` and `Sqlite3Stmt` with `#external`.
  Without this attribute MoonBit treats raw sqlite pointers as MoonBit-managed
  objects, corrupting memory when the handles are dropped. The corrupted heap
  surfaced later as `free(): invalid size` or `double free or corruption`.
