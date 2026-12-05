///|
/// Read-only web access for the foreground agent. These tools are deliberately
/// narrow: public HTTP(S) hostnames only, no redirects, no credentials in the
/// URL, and capped text extraction. They are for single-fact verification;
/// batch crawling still belongs in a durable task with explicit scope.

///|
fn url_host(url : String) -> String {
  let rest = if url.has_prefix("https://") {
    url.substring(start=8, end=url.length())
  } else if url.has_prefix("http://") {
    url.substring(start=7, end=url.length())
  } else {
    ""
  }
  if rest == "" {
    return ""
  }
  let mut end = rest.length()
  match rest.find("/") {
    Some(index) => if index < end { end = index }
    None => ()
  }
  match rest.find("?") {
    Some(index) => if index < end { end = index }
    None => ()
  }
  match rest.find("#") {
    Some(index) => if index < end { end = index }
    None => ()
  }
  rest.substring(start=0, end~)
}

///|
fn ipv4_literal(host : String) -> Bool {
  let mut dots = 0
  let mut digits = 0
  for c in host {
    if c == '.' {
      dots = dots + 1
    } else if c.to_int() >= 48 && c.to_int() <= 57 {
      digits = digits + 1
    } else {
      return false
    }
  }
  dots == 3 && digits > 0
}

///|
/// Empty means valid. Conservative host rules reduce SSRF surface; DNS
/// resolution is still not a trust boundary, so private IP literals and local
/// names are rejected rather than treated as a complete SSRF solution.
pub fn fetch_url_validation_error(
  url : String,
  allow_private~ : Bool = false,
) -> String {
  let trimmed = url.trim(chars=" \t\r\n").to_string()
  if trimmed == "" {
    return "url is required"
  }
  if trimmed.length() > 2048 {
    return "url is too long"
  }
  if !trimmed.has_prefix("https://") && !trimmed.has_prefix("http://") {
    return "only http and https urls are supported"
  }
  let authority = url_host(trimmed)
  if authority == "" {
    return "url host is required"
  }
  if authority.contains("@") {
    return "url credentials are not allowed"
  }
  if authority.has_prefix("[") {
    return "ipv6 literal urls are not supported"
  }
  let host = match authority.rev_find(":") {
    Some(index) => {
      let port_text = authority.substring(
        start=index + 1,
        end=authority.length(),
      )
      if port_text == "" {
        return "url port is invalid"
      }
      let port = @string.parse_int(port_text) catch {
        _ => return "url port is invalid"
      }
      if port < 1 || port > 65535 {
        return "url port is invalid"
      }
      authority.substring(start=0, end=index)
    }
    None => authority
  }
  if host == "" || host.contains(":") {
    return "url host is invalid"
  }
  if !allow_private {
    let lower = host.to_lower()
    if lower == "localhost" ||
      lower.has_suffix(".localhost") ||
      lower.has_suffix(".local") ||
      lower.has_suffix(".internal") {
      return "local hostnames are not allowed"
    }
    if ipv4_literal(lower) {
      return "ip literal urls are not allowed"
    }
  }
  ""
}

///|
pub async fn fetch_url_text(
  url : String,
  allow_private~ : Bool = false,
) -> (Int32, String) raise ProviderError {
  let invalid = fetch_url_validation_error(url, allow_private~)
  if invalid != "" {
    raise ProviderError::Transport(invalid)
  }
  let (response, client) = @http.get_stream(url) catch {
    e => raise ProviderError::Transport(e.to_string())
  }
  defer client.close()
  let mut text = ""
  while text.length() < 120000 {
    let next = client.read_some(max_len=8192) catch {
      e => raise ProviderError::Transport(e.to_string())
    }
    match next {
      Some(bytes) => text = text + decode_utf8_lossy(bytes)
      None => break
    }
  }
  let capped = if text.length() > 120000 {
    text.substring(start=0, end=120000)
  } else {
    text
  }
  (response.code, capped)
}

///|
fn collapse_ws(text : String) -> String {
  let mut out = ""
  let mut pending_space = false
  let mut newlines = 0
  for c in text {
    if c == '\n' || c == '\r' {
      pending_space = false
      if newlines < 2 && out != "" {
        out = out + "\n"
        newlines = newlines + 1
      }
    } else if c == ' ' || c == '\t' {
      pending_space = out != "" && newlines == 0
    } else {
      if pending_space {
        out = out + " "
      }
      pending_space = false
      newlines = 0
      out = out + c.to_string()
    }
  }
  out
}

///|
/// Crude but deterministic HTML-to-text extraction. This is extraction for
/// model consumption, not a browser-grade parser; markup structure is reduced
/// to whitespace and script/style contents are skipped.
pub fn html_to_text(html : String) -> String {
  let mut out = ""
  let mut tag = ""
  let mut in_tag = false
  let mut skipping = false
  for c in html {
    if in_tag {
      if c == '>' {
        let clean = tag.trim(chars=" \t\r\n").to_lower()
        if clean.has_prefix("script") || clean.has_prefix("style") {
          skipping = true
        }
        if clean.has_prefix("/script") || clean.has_prefix("/style") {
          skipping = false
        }
        if !skipping &&
          (
            clean.has_prefix("p") ||
            clean.has_prefix("br") ||
            clean.has_prefix("li") ||
            clean.has_prefix("h1") ||
            clean.has_prefix("h2") ||
            clean.has_prefix("h3") ||
            clean.has_prefix("/p") ||
            clean.has_prefix("/li") ||
            clean.has_prefix("/h1") ||
            clean.has_prefix("/h2") ||
            clean.has_prefix("/h3")
          ) {
          out = out + "\n"
        }
        tag = ""
        in_tag = false
      } else {
        tag = tag + c.to_string()
      }
    } else if c == '<' {
      in_tag = true
      tag = ""
    } else if !skipping {
      out = out + c.to_string()
    }
  }
  collapse_ws(
    out
    .replace(old="&nbsp;", new=" ")
    .replace(old="&amp;", new="&")
    .replace(old="&lt;", new="<")
    .replace(old="&gt;", new=">")
    .replace(old="&quot;", new="\"")
    .replace(old="&#39;", new="'"),
  )
}

///|
fn web_error(action : String, message : String) -> String {
  Json::object({
    "ok": Json::boolean(false),
    "action": action,
    "message": message,
  }).stringify()
}

///|
pub async fn fetch_url_tool_result(
  url : String,
  allow_private~ : Bool = false,
) -> String noraise {
  let clean = url.trim(chars=" \t\r\n").to_string()
  try {
    let (status, raw) = fetch_url_text(clean, allow_private~)
    if status < 200 || status >= 300 {
      return web_error("fetch_url", "http status " + status.to_string())
    }
    let text = if raw.contains("<html") || raw.contains("<!DOCTYPE") {
      html_to_text(raw)
    } else {
      collapse_ws(raw)
    }
    let capped = if text.length() > 12000 {
      text.substring(start=0, end=12000) + "…"
    } else {
      text
    }
    Json::object({
      "ok": Json::boolean(true),
      "action": "fetch_url",
      "url": clean,
      "status": Json::number(status.to_double()),
      "text": capped,
    }).stringify()
  } catch {
    e => web_error("fetch_url", Show::to_string(e))
  }
}

///|
fn web_json_string_field(json : Json, key : String) -> String {
  if json is Object(obj) {
    match obj.get(key) {
      Some(String(value)) => value
      _ => ""
    }
  } else {
    ""
  }
}

///|
fn collect_ddg_topic(topic : Json, out : Array[Json], depth : Int32) -> Unit {
  if out.length() >= 5 || depth > 2 {
    return
  }
  if topic is Object(obj) {
    match obj.get("Topics") {
      Some(Array(topics)) => {
        for child in topics {
          collect_ddg_topic(child, out, depth + 1)
        }
        return
      }
      _ => ()
    }
  }
  let text = web_json_string_field(topic, "Text")
  let url = web_json_string_field(topic, "FirstURL")
  if text != "" && url != "" {
    out.push(Json::object({ "title": text, "url": url }))
  }
}

///|
pub async fn web_search_tool_result(query : String) -> String noraise {
  let clean = query.trim(chars=" \t\r\n").to_string()
  if clean == "" {
    return web_error("web_search", "query is required")
  }
  let url = "https://api.duckduckgo.com/?q=" +
    @percent.encode(clean) +
    "&format=json&no_html=1&skip_disambig=1"
  try {
    let (status, body) = fetch_url_text(url)
    if status < 200 || status >= 300 {
      return web_error("web_search", "http status " + status.to_string())
    }
    let json = @json.parse(body) catch {
      _ => return web_error("web_search", "search response was not JSON")
    }
    let results : Array[Json] = []
    let heading = web_json_string_field(json, "Heading")
    let abstract = web_json_string_field(json, "AbstractText")
    let abstract_url = web_json_string_field(json, "AbstractURL")
    if abstract != "" && abstract_url != "" {
      results.push(
        Json::object({
          "title": if heading == "" {
            abstract
          } else {
            heading
          },
          "url": abstract_url,
          "snippet": abstract,
        }),
      )
    }
    if json is Object(obj) {
      match obj.get("RelatedTopics") {
        Some(Array(topics)) =>
          for topic in topics {
            collect_ddg_topic(topic, results, 0)
          }
        _ => ()
      }
    }
    Json::object({
      "ok": Json::boolean(true),
      "action": "web_search",
      "query": clean,
      "results": Json::array(results),
    }).stringify()
  } catch {
    e => web_error("web_search", Show::to_string(e))
  }
}

///|
/// Async execution path used by the conversation loop. Existing durable board
/// and projection tools remain synchronous; only network tools need await.
pub async fn TaskToolset::execute_async(
  self : TaskToolset,
  call : ToolCall,
) -> String noraise {
  if call.name == "refine_topic" {
    let args = parse_args(call.arguments)
    return refine_topic_tool_result(
      self.topics,
      self.config,
      tool_json_string(args, "topic_id"),
    )
  }
  if call.name == "fetch_url" {
    let args = parse_args(call.arguments)
    return fetch_url_tool_result(tool_json_string(args, "url"))
  }
  if call.name == "web_search" {
    let args = parse_args(call.arguments)
    return web_search_tool_result(tool_json_string(args, "query"))
  }
  self.execute(call)
}
