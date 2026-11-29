///|
/// FR-42: `--quality-hints` requests no-reference qualitative hints in the
/// quality report. Hints are report fields, so a report path is required;
/// no reference directory is needed (that is the no-ground-truth case).
pub fn resolve_quality_hints(
  args : Array[String],
  report_path : String,
) -> Bool raise {
  if !has_flag(args, "--quality-hints") {
    return false
  }
  if report_path == "" {
    raise Failure::Failure("--quality-hints requires --report (FR-42)")
  }
  true
}
