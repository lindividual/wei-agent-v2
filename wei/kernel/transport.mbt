///|
/// The async transport: one POST, SSE in, typed deltas out.
///
/// Retry discipline (mirrors the reference implementation, and the
/// reasons are load-bearing):
/// - max 3 attempts, backoff 1s/3s/9s — with jitter so concurrent
///   sessions don't retry in lockstep;
/// - retryable: network-layer errors and 408/409/425/429/5xx;
/// - once any output has been emitted, never retry — the user would
///   see the reply duplicated, and duplication is worse than failure.
#derive(Show)
pub(all) suberror ProviderError {
  BadStatus(code~ : Int32, body~ : String)
  Transport(String)
}

///|
fn retryable_status(code : Int32) -> Bool {
  match code {
    408 | 409 | 425 | 429 | 500 | 502 | 503 | 504 => true
    _ => false
  }
}

///|
/// Exponential backoff with jitter: 1s, 3s, 9s (+0-0.4s random).
pub fn retry_delay_ms(attempt : Int32, jitter_ms~ : Int32) -> Int32 {
  let base = if attempt <= 1 { 1000 } else { 1000 * pow3(attempt - 1) }
  base + jitter_ms
}

///|
fn pow3(n : Int32) -> Int32 {
  if n <= 0 {
    1
  } else {
    3 * pow3(n - 1)
  }
}

///|
/// Outcome sink: the turn loop implements this to receive streaming pieces.
/// All callbacks are plain synchronous — ordering is guaranteed by the
/// single-threaded transport reading the stream linearly.
pub(all) struct StreamSink {
  on_text : (String) -> Unit
  on_reasoning : (String) -> Unit
  on_usage : (Int32, Int32) -> Unit
  on_notice : (String) -> Unit
  on_tool_call : (StreamToolCallDelta) -> Unit
  on_finish : (String) -> Unit
}

///|
pub fn StreamSink::new(
  on_text~ : (String) -> Unit,
  on_reasoning~ : (String) -> Unit = fn(_s) { () },
  on_usage~ : (Int32, Int32) -> Unit = fn(_i, _o) { () },
  on_notice~ : (String) -> Unit = fn(_s) { () },
  on_tool_call~ : (StreamToolCallDelta) -> Unit = fn(_c) { () },
  on_finish~ : (String) -> Unit = fn(_r) { () },
) -> StreamSink {
  { on_text, on_reasoning, on_usage, on_notice, on_tool_call, on_finish, }
}

///|
fn decode_utf8_lossy(b : Bytes) -> String {
  let sb = StringBuilder()
  @encoding.decode_to(b[:], sb, encoding=UTF8) catch {
    _ => ()
  }
  sb.to_string()
}

///|
fn emit_stream_delta(
  delta : StreamDelta,
  sink : StreamSink,
  emitted : Ref[Bool],
) -> Unit {
  if delta.text != "" {
    emitted.val = true
    (sink.on_text)(delta.text)
  }
  if delta.reasoning != "" {
    emitted.val = true
    (sink.on_reasoning)(delta.reasoning)
  }
  for call in delta.tool_calls {
    // A retry cannot deduplicate tool argument fragments already handed
    // to the caller, so partial tool output disables retry just like text.
    emitted.val = true
    (sink.on_tool_call)(call)
  }
  if delta.finish_reason != "" {
    (sink.on_finish)(delta.finish_reason)
  }
  if delta.input_tokens > 0 || delta.output_tokens > 0 {
    (sink.on_usage)(delta.input_tokens, delta.output_tokens)
  }
}

///|
/// One attempt: open the stream, read to completion.
/// Returns the number of bytes of output emitted (for the retry rule),
/// or raises ProviderError.
async fn attempt_stream(
  config : ProviderConfig,
  messages : Array[Json],
  sink : StreamSink,
  emitted : Ref[Bool],
  tools~ : Array[Json],
) -> Unit raise ProviderError {
  let url = join_endpoint(config.endpoint)
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json",
    "Authorization": "Bearer " + config.api_key,
  }
  let body_json = encode_json_request(config, messages, stream=true, tools~).stringify()
  let body_bytes = @encoding.encode(UTF8, body_json)
  let client = @http.post_stream(url, headers~) catch {
    e => raise Transport(e.to_string())
  }
  defer client.close()
  client.write(body_bytes[:]) catch {
    e => raise Transport(e.to_string())
  }
  let resp = client.end_request() catch { e => raise Transport(e.to_string()) }
  if resp.code < 200 || resp.code >= 300 {
    // read what we can of the error body, capped — it goes into the error
    let mut detail = ""
    let errbody = client.read_some(max_len=1024) catch { _ => None }
    match errbody {
      Some(b) => detail = decode_utf8_lossy(b)
      None => ()
    }
    raise BadStatus(code=resp.code, body=detail)
  }
  let parser = SseParser::new()
  for ;; {
    let next = client.read_some(max_len=8192) catch {
      e => raise Transport(e.to_string())
    }
    match next {
      Some(bytes) => {
        let chunk = decode_utf8_lossy(bytes)
        for ev in parser.feed(chunk) {
          if is_done_sentinel(ev.data) {
            break
          }
          match parse_chunk(ev.data) {
            Some(delta) => emit_stream_delta(delta, sink, emitted)
            None => ()
          }
        }
      }
      None => break
    }
  }
  // flush any trailing event the stream closed without its blank line
  for ev in parser.finish() {
    if !is_done_sentinel(ev.data) {
      match parse_chunk(ev.data) {
        Some(delta) => emit_stream_delta(delta, sink, emitted)
        None => ()
      }
    }
  }
}

///|
/// POST one non-streaming chat completion body and decode the JSON response.
/// This transport is intentionally separate from streaming: task agents need
/// complete tool-call messages, while user-facing chat needs deltas.
pub async fn post_chat_json(
  config : ProviderConfig,
  body : Json,
  jitter_ms~ : Int32 = 0,
) -> Json raise ProviderError {
  let url = join_endpoint(config.endpoint)
  let headers : Map[@http.CaseInsensitiveString, String] = {
    "Content-Type": "application/json",
    "Authorization": "Bearer " + config.api_key,
  }
  let body_bytes = @encoding.encode(UTF8, body.stringify())
  let max_attempts = 3
  let mut last_error : ProviderError = Transport("no attempt was made")
  for attempt = 1; attempt <= max_attempts; attempt = attempt + 1 {
    try {
      let (resp, data) = @http.post(url, body_bytes[:], headers~) catch {
        e => raise Transport(e.to_string())
      }
      let bytes = data.binary()
      let text = decode_utf8_lossy(bytes)
      if resp.code < 200 || resp.code >= 300 {
        raise BadStatus(code=resp.code, body=text)
      }
      return @json.parse(text) catch {
        _ => raise Transport("provider returned invalid JSON")
      }
    } catch {
      e => {
        last_error = e
        let retryable = match e {
          BadStatus(code~, ..) => retryable_status(code)
          Transport(_) => true
        }
        if !retryable || attempt == max_attempts {
          raise e
        }
        @async.sleep(retry_delay_ms(attempt, jitter_ms~))
      }
    }
  }
  raise last_error
}

///|
/// Stream one chat completion with retries.
/// `jitter` is injectable so tests can run deterministic and fast.
pub async fn stream_chat_json(
  config : ProviderConfig,
  messages : Array[Json],
  sink : StreamSink,
  tools~ : Array[Json] = [],
  jitter_ms~ : Int32 = 0,
) -> Unit raise ProviderError {
  let max_attempts = 3
  let emitted : Ref[Bool] = { val: false, }
  let mut last_error : ProviderError = Transport("no attempt was made")
  for attempt = 1; attempt <= max_attempts; attempt = attempt + 1 {
    try {
      attempt_stream(config, messages, sink, emitted, tools~)
      return
    } catch {
      e => {
        last_error = e
        let retryable = match e {
          BadStatus(code~, ..) => retryable_status(code)
          Transport(_) => true
        }
        if !retryable || emitted.val || attempt == max_attempts {
          raise e
        }
        let wait = retry_delay_ms(attempt, jitter_ms~)
        (sink.on_notice)(
          "请求失败，" +
          (wait / 1000).to_string() +
          "s 后重试（第 " +
          (attempt + 1).to_string() +
          " 次）",
        )
        @async.sleep(wait)
      }
    }
  }
  raise last_error
}

///|
/// Compatibility wrapper for plain text conversation messages.
pub async fn stream_chat(
  config : ProviderConfig,
  messages : Array[ChatMessage],
  sink : StreamSink,
  jitter_ms~ : Int32 = 0,
) -> Unit raise ProviderError {
  let encoded = messages.map(fn(message) {
    Json::object({ "role": message.role, "content": message.content })
  })
  stream_chat_json(config, encoded, sink, jitter_ms~)
}
