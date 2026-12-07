///|
/// Prompt assembly contract (from Mado `prompt.mbt`, Dengs and Wei).
///
/// One rule decides placement: will this sentence still be true next turn?
/// Stable sections go to `system` (cache-friendly, in declared order:
/// identity → rules → tools → memory). Volatile sections (date, scene,
/// UI state, retrieved context) go to one trailing user context block so
/// they never push the stable prefix out of the provider cache.
pub(all) struct Section {
  title : String
  body : String
  stable : Bool
  /// Character cap; 0 = unlimited. Truncation never splits a code point.
  max_chars : Int32
}

///|
pub fn Section::stable(
  title : String,
  body : String,
  max_chars~ : Int32 = 0,
) -> Section {
  { title, body, stable: true, max_chars, }
}

///|
pub fn Section::dynamic(
  title : String,
  body : String,
  max_chars~ : Int32 = 0,
) -> Section {
  { title, body, stable: false, max_chars, }
}

///|
#derive(Eq, Debug)
pub(all) struct Assembled {
  system : String
  context : String
}

///|
pub fn truncate_chars(s : String, max_chars : Int32) -> String {
  if max_chars <= 0 || s.char_length() <= max_chars {
    return s
  }
  let buf = StringBuilder()
  let mut n = 0
  for c in s {
    if n >= max_chars {
      break
    }
    buf.write_char(c)
    n += 1
  }
  buf.write_string("…")
  buf.to_string()
}

///|
fn render(section : Section) -> String {
  let body = truncate_chars(
    section.body.trim(chars=" \t\r\n").to_owned(),
    section.max_chars,
  )
  if section.title == "" {
    body
  } else {
    "## " + section.title + "\n" + body
  }
}

///|
pub fn assemble(sections : Array[Section]) -> Assembled {
  let stable = []
  let dynamic = []
  for s in sections {
    if s.body.trim(chars=" \t\r\n").is_empty() {
      continue
    }
    if s.stable {
      stable.push(render(s))
    } else {
      dynamic.push(render(s))
    }
  }
  { system: stable.join("\n\n"), context: dynamic.join("\n\n"), }
}
