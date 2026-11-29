///|
test "shell_quote protects ffmpeg arguments (FR-30)" {
  inspect(shell_quote("plain.ppm"), content="'plain.ppm'")
  inspect(shell_quote("a b.mp4"), content="'a b.mp4'")
  inspect(shell_quote("a'b.mp4"), content="'a'\\''b.mp4'")
  inspect(shell_quote("x; rm -rf /"), content="'x; rm -rf /'")
}
