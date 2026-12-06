///|
test "write_file_private: content round-trips and perms are 0600" {
  let path = @sys.temp_dir() + "/wei-posix-test-secret.txt"
  ignore(@fs.remove_file(path)) catch {
    _ => ()
  }
  let content = @encoding.encode(UTF8, "sk-test-甲乙丙")
  @sys.write_file_private(path, content)
  assert_eq(@sys.stat_mode(path), 0o600)
  let back = @fs.read_file_to_bytes(path)
  assert_eq(back, content)
  // tightening a loosened file
  @sys.write_file_private(path, content)
  assert_true(@sys.chmod_private(path) is _)
  assert_eq(@sys.stat_mode(path), 0o600)
}
