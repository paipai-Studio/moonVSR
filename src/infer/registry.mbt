///|
/// FR-23: local model registry with integrity metadata.
///
/// A registry is a directory holding a `manifest.json` (the metadata
/// inventory) plus the registered model files themselves. Every entry
/// records the file's sha256, byte size, declared format and tensor
/// layout, so a model that is corrupted or tampered with after
/// registration is rejected at resolve time with an explicit error.

///|
pub const REGISTRY_MANIFEST_FORMAT : String = "moonvsr-model-registry/1"

///|
pub const REGISTRY_MANIFEST_NAME : String = "manifest.json"

///|
pub struct ModelEntry {
  name : String
  version : Int32
  format : String
  path : String
  sha256 : String
  size : Int32
  layout : String
}

///|
pub fn ModelEntry::name(self : ModelEntry) -> String {
  self.name
}

///|
pub fn ModelEntry::version(self : ModelEntry) -> Int32 {
  self.version
}

///|
pub fn ModelEntry::format(self : ModelEntry) -> String {
  self.format
}

///|
pub fn ModelEntry::sha256(self : ModelEntry) -> String {
  self.sha256
}

///|
/// One-line summary for list output, e.g.
/// "sample_unsharp_v1@1 sample-json 234 B ab12c3.. nhwc".
pub fn ModelEntry::summary(self : ModelEntry) -> String {
  "\{self.name}@\{self.version} \{self.format} \{self.size} B \{self.sha256_prefix()} \{self.layout}"
}

///|
pub fn ModelEntry::sha256_prefix(self : ModelEntry) -> String {
  let n = self.sha256.length()
  if n >= 12 {
    self.sha256[:12].to_owned()
  } else {
    self.sha256
  }
}

///|
/// Validates the structural fields of an entry (FR-23 registry hygiene).
fn validate_entry(e : ModelEntry) -> Unit raise {
  if e.name == "" {
    raise Failure::Failure("registry entry has no name")
  }
  for i in 0..<e.name.length() {
    let c = e.name.unsafe_get(i).to_int()
    let ok = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 45 || c == 95
    if !ok {
      raise Failure::Failure(
        "registry entry name \"\{e.name}\" contains invalid characters (allowed: a-z A-Z 0-9 - _)",
      )
    }
  }
  if e.version < 1 {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has invalid version \{e.version} (must be >= 1)",
    )
  }
  if e.format != "sample-json" && e.format != "onnx" {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has unknown format \"\{e.format}\" (available: sample-json, onnx)",
    )
  }
  if e.path == "" {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has no file path",
    )
  }
  if !is_sha256_hex(e.sha256) {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has malformed sha256 (expected 64 lowercase hex chars)",
    )
  }
  if e.size <= 0 {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has non-positive size \{e.size}",
    )
  }
  if e.layout != "nhwc" && e.layout != "nchw" {
    raise Failure::Failure(
      "registry entry \"\{e.name}\" has unknown layout \"\{e.layout}\" (available: nhwc, nchw)",
    )
  }
}

///|
/// Parses a manifest entry object (name/version/format/path/sha256/size/layout).
fn parse_manifest_entry(obj : Map[String, Json]) -> ModelEntry raise {
  let str_field = fn(key : String) -> String raise {
    match obj.get(key) {
      Some(String(s)) => s
      _ => raise Failure::Failure("manifest entry field \"\{key}\" must be a string")
    }
  }
  let num_field = fn(key : String) -> Int32 raise {
    match obj.get(key) {
      Some(Number(n, ..)) => n.to_int()
      _ => raise Failure::Failure("manifest entry field \"\{key}\" must be a number")
    }
  }
  {
    name: str_field("name"),
    version: num_field("version"),
    format: str_field("format"),
    path: str_field("path"),
    sha256: str_field("sha256"),
    size: num_field("size"),
    layout: str_field("layout"),
  }
}

///|
/// Builds the manifest JSON document for a set of entries.
fn manifest_json(entries : Array[ModelEntry]) -> String {
  let mut body = ""
  for i in 0..<entries.length() {
    let e = entries[i]
    if i > 0 {
      body = body + ","
    }
    body = body +
      "{\"name\":\"\{e.name}\",\"version\":\{e.version},\"format\":\"\{e.format}\",\"path\":\"\{e.path}\",\"sha256\":\"\{e.sha256}\",\"size\":\{e.size},\"layout\":\"\{e.layout}\"}"
  }
  "{\"format\":\"\{REGISTRY_MANIFEST_FORMAT}\",\"entries\":[\{body}]}"
}

///|
/// Local model registry rooted at directory `dir`.
pub struct ModelRegistry {
  dir : String
  entries : Array[ModelEntry]
}

///|
/// Registry file name layout: `<name>@<version><ext>` (e.g.
/// `sample_unsharp_v1@1.json`), next to `manifest.json`.
fn registry_file_name(name : String, version : Int32, ext : String) -> String {
  "\{name}@\{version}\{ext}"
}

///|
/// True when `ref` matches the `name@version` reference syntax.
pub fn is_registry_ref(model_ref : String) -> Bool {
  let at = ref_idx_of(model_ref, '@')
  if at <= 0 {
    return false
  }
  let vpart = model_ref[at + 1:].to_owned()
  if vpart == "" {
    return false
  }
  let mut ok = true
  for i in 0..<vpart.length() {
    let c = vpart.unsafe_get(i).to_int()
    if c < 48 || c > 57 {
      ok = false
    }
  }
  ok
}

///|
fn last_idx_of(s : String, target : Char) -> Int {
  let tcode = target.to_int()
  let mut found = -1
  for i in 0..<s.length() {
    if s.unsafe_get(i).to_int() == tcode {
      found = i
    }
  }
  found
}

///|
fn ref_idx_of(s : String, target : Char) -> Int {
  let tcode = target.to_int()
  let mut found = -1
  for i in 0..<s.length() {
    if found < 0 && s.unsafe_get(i).to_int() == tcode {
      found = i
    }
  }
  found
}

///|
/// Splits `name@version` into its parts (assumes is_registry_ref holds).
pub fn parse_registry_ref(model_ref : String) -> (String, Int32) {
  let at = ref_idx_of(model_ref, '@')
  let name = model_ref[:at].to_owned()
  let vtext = model_ref[at + 1:].to_owned()
  let mut v = 0
  for i in 0..<vtext.length() {
    v = v * 10 + (vtext.unsafe_get(i).to_int() - 48)
  }
  (name, v)
}

///|
/// Loads the registry manifest from `dir/manifest.json`. A missing
/// manifest yields an empty registry (so `register` can bootstrap one).
pub fn ModelRegistry::load(dir : String) -> ModelRegistry raise {
  let manifest_path = dir + "/" + REGISTRY_MANIFEST_NAME
  if !@fs.path_exists(manifest_path) {
    return { dir, entries: [] }
  }
  let data = try {
    @fs.read_file(manifest_path)
  } catch {
    e => raise Failure::Failure("cannot read model registry manifest \{manifest_path}: \{e}")
  }
  let text = @utf8.decode_lossy(data)
  let json = try {
    @json.parse(text)
  } catch {
    e => raise Failure::Failure("model registry manifest \{manifest_path} is not valid JSON: \{e}")
  }
  let entries_obj = match json {
    Object(o) => o
    _ => raise Failure::Failure("model registry manifest must be a JSON object")
  }
  match entries_obj.get("format") {
    Some(String(fmt)) =>
      if fmt != REGISTRY_MANIFEST_FORMAT {
        raise Failure::Failure(
          "model registry manifest has unsupported format \"\{fmt}\" (expected \{REGISTRY_MANIFEST_FORMAT})",
        )
      }
    _ =>
      raise Failure::Failure("model registry manifest field \"format\" must be a string")
  }
  let arr = match entries_obj.get("entries") {
    Some(Array(a)) => a
    _ => raise Failure::Failure("model registry manifest field \"entries\" must be an array")
  }
  let entries : Array[ModelEntry] = []
  for i in 0..<arr.length() {
    let obj = match arr[i] {
      Object(o) => o
      _ => raise Failure::Failure("manifest entry #\{i} must be a JSON object")
    }
    let entry = parse_manifest_entry(obj)
    validate_entry(entry)
    entries.push(entry)
  }
  { dir, entries }
}

///|
/// Registers the model file at `source_path` under `name` and `version`:
/// computes the sha256, copies the file into the registry directory and
/// updates the manifest. Re-registering the same bytes under the same
/// name/version is idempotent; different bytes are rejected as an
/// integrity conflict.
pub fn ModelRegistry::register(
  self : ModelRegistry,
  source_path : String,
  name : String,
  version : Int32,
) -> ModelEntry raise {
  // ensure the registry directory exists (create_dir fails silently when
  // the directory is already present)
  try {
    @fs.create_dir(self.dir)
  } catch {
    _ => ()
  }
  let data = try {
    @fs.read_file(source_path)
  } catch {
    e => raise Failure::Failure("cannot read model file \{source_path}: \{e}")
  }
  let digest = sha256_digest(data)
  let size = data.length()
  // extension must map to a supported dispatch format; scan from the end
  // so dotted directories in the path do not confuse the split
  let ext_idx = last_idx_of(source_path, '.')
  let ext = if ext_idx < 0 {
    ""
  } else {
    source_path[ext_idx:].to_owned()
  }
  let format = if ext == ".json" {
    "sample-json"
  } else if ext == ".onnx" {
    "onnx"
  } else {
    raise Failure::Failure(
      "unsupported model extension \"\{ext}\" (registry accepts .json and .onnx)",
    )
  }
  let layout = if format == "onnx" {
    "nchw"
  } else {
    "nhwc"
  }
  let candidate : ModelEntry = {
    name,
    version,
    format,
    path: registry_file_name(name, version, ext),
    sha256: digest,
    size,
    layout,
  }
  validate_entry(candidate)
  for i in 0..<self.entries.length() {
    let e = self.entries[i]
    if e.name == name && e.version == version {
      if e.sha256 == digest && e.size == size {
        // idempotent: same bytes already registered. The registry copy is
        // rewritten as well, so re-registration heals a corrupted or
        // tampered file instead of silently keeping bad content.
        try {
          @fs.write_bytes_to_file(self.dir + "/" + candidate.path, data)
        } catch {
          _ => ()
        }
        return e
      }
      raise Failure::Failure(
        "registry conflict: \{name}@\{version} is already registered with sha256 \{e.sha256_prefix()}.. (new bytes hash to \{candidate.sha256_prefix()}..); pick a different version",
      )
    }
  }
  try {
    @fs.write_bytes_to_file(self.dir + "/" + candidate.path, data)
  } catch {
    _ => raise Failure::Failure("cannot write model file into registry directory \{self.dir}")
  }
  self.entries.push(candidate)
  let manifest = self.dir + "/" + REGISTRY_MANIFEST_NAME
  try {
    @fs.write_bytes_to_file(manifest, @utf8.encode(manifest_json(self.entries)))
  } catch {
    _ => raise Failure::Failure("cannot write model registry manifest \{manifest}")
  }
  candidate
}

///|
/// Integrity failure details for one entry, as reported by resolve/verify.
fn integrity_error(e : ModelEntry, actual : String) -> Failure {
  Failure::Failure(
    "model integrity check failed: \{e.name}@\{e.version} sha256 mismatch (expected \{e.sha256}, got \{actual}); the model file is corrupted or was tampered with",
  )
}

///|
/// Resolves a registered model to its file path, enforcing FR-23
/// integrity: the file's current sha256 must match the manifest entry.
/// Missing files and tampered/corrupted content raise explicit errors.
pub fn ModelRegistry::resolve(
  self : ModelRegistry,
  name : String,
  version : Int32,
) -> String raise {
  let mut found : ModelEntry? = None
  for i in 0..<self.entries.length() {
    let e = self.entries[i]
    if e.name == name && e.version == version {
      found = Some(e)
    }
  }
  let e = match found {
    Some(e) => e
    None =>
      raise Failure::Failure(
        "unknown model \{name}@\{version} in registry \{self.dir} (registered: \{self.registered_names()})",
      )
  }
  let path = self.dir + "/" + e.path
  if !@fs.path_exists(path) {
    raise Failure::Failure(
      "model file missing: \{e.name}@\{e.version} is registered but \{path} does not exist",
    )
  }
  let data = try {
    @fs.read_file(path)
  } catch {
    err => raise Failure::Failure("cannot read registered model \{path}: \{err}")
  }
  let actual = sha256_digest(data)
  if actual != e.sha256 {
    raise integrity_error(e, actual)
  }
  path
}

///|
/// Verifies every registry entry against its recorded sha256; returns the
/// per-entry pass/fail flags (order matches the manifest).
pub fn ModelRegistry::verify_all(self : ModelRegistry) -> Array[Bool] {
  let flags : Array[Bool] = []
  for i in 0..<self.entries.length() {
    let e = self.entries[i]
    let path = self.dir + "/" + e.path
    let ok = try {
      let data = @fs.read_file(path)
      sha256_digest(data) == e.sha256
    } catch {
      _ => false
    }
    flags.push(ok)
  }
  flags
}

///|
fn ModelRegistry::registered_names(self : ModelRegistry) -> String {
  let mut s = ""
  for i in 0..<self.entries.length() {
    if i > 0 {
      s = s + ", "
    }
    let e = self.entries[i]
    s = s + "\{e.name}@\{e.version}"
  }
  if s == "" {
    "-"
  } else {
    s
  }
}

///|
pub fn ModelRegistry::entry_count(self : ModelRegistry) -> Int32 {
  self.entries.length()
}

///|
pub fn ModelRegistry::entries(self : ModelRegistry) -> Array[ModelEntry] {
  self.entries
}

///|
pub fn ModelEntry::size(self : ModelEntry) -> Int32 {
  self.size
}

///|
pub fn ModelEntry::layout(self : ModelEntry) -> String {
  self.layout
}
