/**
 * Host half of the @local/wei-v2-spike bundle.
 *
 * Registered assets (all optional at load time, see apply):
 *   - one session projection with key 'wei' whose wire view feeds the four
 *     Wei panels in the Client;
 *   - three model-facing tools: wei_topic_assign / wei_task_create /
 *     wei_output_publish;
 *   - three user-facing slash commands driving the same operations:
 *     /wei-topic /wei-task /wei-output.
 *
 * The operation and its durable record are the same thing: the Host never
 * stores plugin state. UI commands are logged as command/run and model calls
 * as tool/call (both committed by the framework), and the projection folds
 * those two event types only. Tool/command return values never feed state.
 *
 * Evidence for every API below (installed 0.2.1-rc.5 build, unpacked under
 * /tmp/dsh-* and /tmp/dsh-src):
 *   - Host plugin export form: dsh-agent-preset/skills/cordis-plugin-development/
 *     references/host-plugin.md section 'Host plugin export forms' (apply).
 *   - Projection unit contract: dsh-session-projection/README.zh.md
 *     sections '定义投影单元' and '注册与读取'; the registry calls
 *     stateSchema.parse / wire.viewSchema.parse only
 *     (dsh-session-projection/lib/index.js:254,258,296,304,421,432), and calls
 *     init(header, inheritedEventCount) (lib/index.js:66).
 *   - Header identity: dsh-session/lib/index.js:1818-1829 builds
 *     { version: 4, id, createdAt, ... }, so header.id is the SessionId.
 *   - Tool registration: dsh-tools/README.zh.md section '注册工具'
 *     (defineTool author DSL: per-property required: true, compiled by
 *     parameterSchemaSpecToJsonSchema, lib/index.js:838-884); raw registry
 *     contract { name, description, parameters, output: { schema, render } }
 *     at lib/index.js:2974-2986.
 *   - Command registration: dsh-commands/README.zh.md section '注册命令';
 *     normalizeDefinition requires name/description/handler and optional
 *     input.hint (lib/index.js:161-199); execute() appends
 *     command/run { commandId, name, args?, source } before the handler and
 *     command/done { commandId, kind, text? } after it (lib/index.js:352-377).
 *   - Session event payloads: SessionEventMap declaration in
 *     dsh-api-session-controller/lib/typert.host.js:2807 --
 *     'tool/call': { turn, step, callId, name, arguments: string } and
 *     'command/run': { commandId, name, args?: string, source };
 *     'user/message': UserMessage (the message itself),
 *     'assistant/message': { turn, step, message: AssistantMessage, ... },
 *     MessageBase = { id, content, source } (typert.host.js:2531).
 *     tool/call is appended by dsh-agent-loop/lib/index.js:680-687.
 *   - Optional services: cordis registry ctx.inject(deps, callback)
 *     (cordis/src/registry.ts:47-53), used the same way by
 *     dsh-subagent/lib/index.js:3009 for the optional projection registry.
 *   - schemastery validators are callable (validate('foo') returns 'foo',
 *     throws on type errors): @deepseek-ai/schemastery/README.md section
 *     'Basic Examples'; string unions are supported
 *     (dsh-user-approval/lib/index.js:74).
 *
 * subagent note (verification target 4): wei_task_create deliberately does
 * NOT start a subagent in this spike. The real call shape, once a task should
 * spawn one, is (dsh-subagent/README.zh.md sections '本地与外部子级' and
 * 'Activation 容量'; a real caller is
 * dsh-experimental-agent-team/lib/index.js:1032-1044):
 *
 *   const started = await ctx.subagents.startActivation({
 *     delivery: 'parent',          // or 'caller' to await the result
 *     provider: 'spawn',           // or 'fork'; external backends are one-shot
 *     label: title,                // short human label
 *     request: { prompt: goal, parent: exec.agent },
 *     signal: exec.signal,
 *   })
 *   // started: { childId, messageId?, result, dispose }
 *   // result settles after cleanup; dispose() cancels this activation.
 *   // Capacity defaults: maxActiveSubagents 8 (dsh-subagent Config), and
 *   // delegation depth is caller-provided (tools default to 1).
 *   // A child keeps the parent's permission roots, so a task cwd outside the
 *   // workspace root is rejected under workspace-write.
 */

// This spike imports nothing from the DSH installation. A linked bundle cannot
// resolve '@deepseek-ai/*' (ERR_MODULE_NOT_FOUND at activation, verified by
// booting the Web profile on 2026-11-08), so the two helpers a published
// bundle would import are inlined here: a minimal projection-schema adapter,
// and the raw tool-registry shape dsh-tools accepts
// ({ name, description, parameters: JSON Schema, output: { schema, render },
// execute } — see dsh-tools/lib/index.js:2974-2986; defineTool is only the
// author-DSL wrapper at lib/index.js:838-884).

/** Projection key the Client reads from projectionsBySession['wei']. */
const PROJECTION_KEY = 'wei'
/** Bump when state fields or fold semantics change (README section 持久检查点). */
const STATE_VERSION = 2
/** recent keeps the newest five messages (data contract). */
const RECENT_LIMIT = 5
/** Longest message preview embedded in the brief. */
const BRIEF_PREVIEW_LIMIT = 80

const TOPIC_STATUSES = ['open', 'done']
const TASK_STATUSES = ['queued', 'running', 'done']

// ---------------------------------------------------------------------------
// Schemas
// ---------------------------------------------------------------------------
// The projection is written as plain JSON (stateSchema.parse results are
// checkpointed), so every schema below describes plain data only.

/** @throws when the value is not a plain object. */
function assertRecord(value, label) {
  if (!isPlainRecord(value)) throw new TypeError(label + ' must be an object')
}

/** @throws when the value is not a string. */
function assertText(value, label) {
  if (typeof value !== 'string') throw new TypeError(label + ' must be a string')
}

/** @throws when the value is not a finite number. */
function assertNumber(value, label) {
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new TypeError(label + ' must be a finite number')
}

/** @throws when the value is not an array of items accepted by check. */
function assertList(value, label, check) {
  if (!Array.isArray(value)) throw new TypeError(label + ' must be an array')
  value.forEach((item, index) => check(item, label + '[' + index + ']'))
}

/** @throws when the value is not one of the statuses. */
function assertStatus(value, label, statuses) {
  if (!statuses.includes(value)) throw new TypeError(label + ' must be one of ' + statuses.join(' / '))
}

function assertTopic(value, label) {
  assertRecord(value, label)
  assertText(value.id, label + '.id')
  assertText(value.title, label + '.title')
  assertStatus(value.status, label + '.status', TOPIC_STATUSES)
}

function assertTask(value, label) {
  assertRecord(value, label)
  assertText(value.id, label + '.id')
  assertText(value.title, label + '.title')
  assertStatus(value.status, label + '.status', TASK_STATUSES)
}

function assertOutput(value, label) {
  assertRecord(value, label)
  assertText(value.id, label + '.id')
  assertText(value.title, label + '.title')
  assertText(value.kind, label + '.kind')
}

function assertRecent(value, label) {
  assertRecord(value, label)
  assertText(value.id, label + '.id')
  assertStatus(value.role, label + '.role', ['user', 'assistant'])
  assertText(value.text, label + '.text')
}

function assertBrief(value, label) {
  assertRecord(value, label)
  assertNumber(value.generatedAt, label + '.generatedAt')
  assertList(value.lines, label + '.lines', assertText)
}

/** The wire view shape, also used as the projection state shape. */
function assertWeiView(value, label = 'wei view') {
  assertRecord(value, label)
  assertText(value.sessionId, label + '.sessionId')
  assertList(value.topics, label + '.topics', assertTopic)
  assertList(value.tasks, label + '.tasks', assertTask)
  assertList(value.outputs, label + '.outputs', assertOutput)
  assertBrief(value.brief, label + '.brief')
  assertList(value.recent, label + '.recent', assertRecent)
}

/**
 * The registry only ever calls .parse() on the two schemas handed to it
 * (dsh-session-projection/lib/index.js:254,258,296,304). This adapter keeps
 * that contract with no dependency: parse validates and returns the value, and
 * a violation throws instead of being swallowed.
 *
 * @param {(value: unknown, label?: string) => void} check - validator.
 * @returns {{ parse: (value: unknown) => unknown }} the registry-facing form.
 */
const parseable = (check) => ({ parse: (value) => (check(value), value) })

const weiViewSchema = parseable(assertWeiView)

// ---------------------------------------------------------------------------
// Plain-data helpers
// ---------------------------------------------------------------------------

/** @returns whether the value is a plain non-array object. */
function isPlainRecord(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

/**
 * Parse the one-line JSON payload shared by commands and tools.
 *
 * Command payloads arrive as the raw text after the command name (a leading
 * space included, see parseCommand in dsh-commands/lib/index.js:120-133);
 * model payloads arrive as the JSON text in tool/call.arguments
 * (SessionEventMap, typert.host.js:2807). Both are JSON text for the same
 * operation, so both go through this single parser.
 *
 * @param {unknown} value - JSON text, or an already-parsed record.
 * @returns {Record<string, unknown> | undefined} the record, or undefined.
 */
function parseJsonObject(value) {
  if (typeof value === 'string') {
    const text = value.trim()
    if (text.length === 0) return undefined
    let parsed
    try {
      parsed = JSON.parse(text)
    } catch {
      return undefined
    }
    return isPlainRecord(parsed) ? parsed : undefined
  }
  return isPlainRecord(value) ? value : undefined
}

/**
 * @param {unknown} value - candidate text field.
 * @returns {string | undefined} trimmed non-empty text, or undefined.
 */
function readText(value) {
  if (typeof value !== 'string') return undefined
  const text = value.trim()
  return text.length === 0 ? undefined : text
}

/** Map a published path's extension to the view's kind. */
const OUTPUT_KIND_BY_EXTENSION = new Map([
  ...['png', 'jpg', 'jpeg', 'webp', 'gif', 'svg'].map((extension) => [extension, 'image']),
  ...['md', 'markdown', 'txt', 'pdf', 'doc', 'docx', 'rtf'].map((extension) => [extension, 'document']),
  ...['csv', 'tsv', 'xls', 'xlsx', 'json', 'yml', 'yaml'].map((extension) => [extension, 'data']),
])

/**
 * @param {string} path - published file path.
 * @returns {string} image / document / data / file.
 */
function outputKindOf(path) {
  const match = /\.[a-z0-9]+$/iu.exec(path)
  if (match === null) return 'file'
  const extension = match[0].slice(1).toLowerCase()
  return OUTPUT_KIND_BY_EXTENSION.get(extension) ?? 'file'
}

/**
 * Concatenate the text blocks of one message.
 *
 * Message shapes: user/message data is the UserMessage itself and
 * assistant/message data wraps it in message (SessionEventMap,
 * typert.host.js:2807); MessageBase.content is a ContentBlock[]
 * (typert.host.js:2531) whose TextBlock is { type: 'text', text }
 * (typert.host.js:3123).
 *
 * @param {unknown} content - candidate content block array.
 * @returns {string | undefined} joined text, or undefined when there is none.
 */
function textOfContent(content) {
  if (!Array.isArray(content)) return undefined
  const parts = []
  for (const block of content) {
    if (block === null || typeof block !== 'object') continue
    if (block.type !== 'text' || typeof block.text !== 'string') continue
    const text = block.text.trim()
    if (text.length > 0) parts.push(text)
  }
  return parts.length === 0 ? undefined : parts.join('\n')
}

/**
 * @param {string} text - message text.
 * @returns {string} single-line preview for the brief.
 */
function previewText(text) {
  const singleLine = text.replace(/\s+/gu, ' ').trim()
  if (singleLine.length <= BRIEF_PREVIEW_LIMIT) return singleLine
  return singleLine.slice(0, BRIEF_PREVIEW_LIMIT - 1) + '\u2026'
}

/**
 * Derive the brief from the current view state.
 *
 * The brief is plain data: the Client renders these lines verbatim, so the
 * spike keeps them in English (localizing projection data is an open question,
 * see the delivery report).
 *
 * @param {object} state - current view state.
 * @param {number} generatedAt - event time of the state change.
 * @returns {{generatedAt: number, lines: string[]}} the brief.
 */
function buildBrief(state, generatedAt) {
  const count = (items, status) => items.reduce((total, item) => (item.status === status ? total + 1 : total), 0)
  const last = state.recent[state.recent.length - 1]
  return {
    generatedAt,
    lines: [
      '* Topics: ' + count(state.topics, 'open') + ' open, ' + count(state.topics, 'done') + ' done',
      '* Tasks: ' + count(state.tasks, 'queued') + ' queued, ' + count(state.tasks, 'running') + ' running, ' + count(state.tasks, 'done') + ' done',
      '* Outputs: ' + state.outputs.length,
      last === undefined ? '* Recent: none yet' : '* Recent: ' + last.role + ' \u2014 ' + previewText(last.text),
    ],
  }
}

/**
 * @param {{id?: string}} header - Session header (SessionStore.prepare in
 *   dsh-session/lib/index.js:1818-1829); the id falls back to an empty string.
 * @returns {object} the empty view state.
 */
function emptyState(header) {
  const sessionId = header !== null && typeof header === 'object' && typeof header.id === 'string' ? header.id : ''
  return {
    sessionId,
    topics: [],
    tasks: [],
    outputs: [],
    brief: { generatedAt: 0, lines: [] },
    recent: [],
  }
}

// ---------------------------------------------------------------------------
// Fold: tool/call + command/run + the two message types
// ---------------------------------------------------------------------------

/**
 * Tool name and command name for the same operation. The projection recognises
 * both spellings because the UI records command/run while the model records
 * tool/call (data contract: one operation, two callers).
 * @type {ReadonlyMap<string, string>}
 */
const OPERATION_BY_NAME = new Map([
  ['wei_topic_assign', 'topic'],
  ['wei-topic', 'topic'],
  ['wei_task_create', 'task'],
  ['wei-task', 'task'],
  ['wei_output_publish', 'output'],
  ['wei-output', 'output'],
])

/**
 * @param {string} operation - topic / task / output.
 * @param {Record<string, unknown>} args - parsed payload.
 * @returns {{title: string, goal?: string, outputKind?: string} | undefined}
 */
function deriveRecord(operation, args) {
  if (operation === 'topic') {
    const title = readText(args.title)
    return title === undefined ? undefined : { title }
  }
  if (operation === 'task') {
    const title = readText(args.title)
    if (title === undefined) return undefined
    return { title, goal: readText(args.goal) ?? '' }
  }
  const title = readText(args.title)
  const path = readText(args.path)
  if (title === undefined || path === undefined) return undefined
  return { title, outputKind: outputKindOf(path) }
}

/**
 * Fold one recorded operation event (tool/call or command/run).
 *
 * The record id is derived from the event seq ('t' + seq), which is stable
 * across replay and fork; a model call and the matching UI command each refer
 * to their own seq and never collide.
 *
 * @param {object} state - projection state before the event.
 * @param {{seq: number, time: number}} event - committed session event.
 * @param {unknown} name - tool or command name.
 * @param {unknown} rawArguments - JSON text payload.
 * @returns {object} the original state for unrelated input, else the next state.
 */
function foldRecordedOperation(state, event, name, rawArguments) {
  const operation = OPERATION_BY_NAME.get(name)
  if (operation === undefined) return state
  const args = parseJsonObject(rawArguments)
  if (args === undefined) return state
  const record = deriveRecord(operation, args)
  if (record === undefined) return state
  const id = 't' + event.seq
  const time = typeof event.time === 'number' ? event.time : state.brief.generatedAt
  const next = { ...state }
  if (operation === 'topic') next.topics = [...state.topics, { id, title: record.title, status: 'open' }]
  else if (operation === 'task') next.tasks = [...state.tasks, { id, title: record.title, status: 'queued' }]
  else next.outputs = [...state.outputs, { id, title: record.title, kind: record.outputKind }]
  next.brief = buildBrief(next, time)
  return next
}

/**
 * Fold one user or assistant message into recent (newest five).
 *
 * @param {object} state - projection state before the event.
 * @param {{seq: number, time: number}} event - committed session event.
 * @param {string} role - user or assistant.
 * @param {unknown} content - message content blocks.
 * @returns {object} the original state when there is no text, else the next state.
 */
function foldMessage(state, event, role, content) {
  const text = textOfContent(content)
  if (text === undefined) return state
  const time = typeof event.time === 'number' ? event.time : state.brief.generatedAt
  const next = {
    ...state,
    recent: [...state.recent, { id: 'm' + event.seq, role, text }].slice(-RECENT_LIMIT),
  }
  next.brief = buildBrief(next, time)
  return next
}

/**
 * Pure, synchronous fold. Every event that is not a tool call, a Wei command,
 * or a message returns the SAME state reference, so the registry skips all
 * downstream work (dsh-session-projection/README.zh.md section 定义投影单元).
 *
 * @param {object} state - projection state before the event.
 * @param {{type: string, seq: number, time: number, data: object}} event - committed session event.
 * @returns {object} the original or advanced state.
 */
function applyWeiEvent(state, event) {
  switch (event.type) {
    case 'tool/call':
      return foldRecordedOperation(state, event, event.data.name, event.data.arguments)
    case 'command/run': {
      const name = event.data.name
      if (typeof name !== 'string' || !name.startsWith('wei-')) return state
      return foldRecordedOperation(state, event, name, event.data.args)
    }
    case 'user/message':
      // The Host logs injected runtime context and the time snapshot as
      // user-role events (source.kind 'runtime-context' / 'time-context', see
      // dsh-agent-loop/lib/index.js:1069-1073). They are not something the user
      // said, so the conversation view keeps only authored turns.
      return event.data !== undefined && event.data.source !== undefined && event.data.source.kind !== 'user'
        ? state
        : foldMessage(state, event, 'user', event.data.content)
    case 'assistant/message':
      return foldMessage(state, event, 'assistant', event.data.message === undefined ? undefined : event.data.message.content)
    default:
      return state
  }
}

/**
 * One projection unit: state and wire view share the same plain-JSON shape, so
 * view returns the state reference itself and the registry's Object.is gate
 * publishes only real changes.
 */
const weiProjectionDefinition = {
  key: PROJECTION_KEY,
  stateSchema: weiViewSchema,
  stateVersion: STATE_VERSION,
  init: (header) => emptyState(header),
  apply: applyWeiEvent,
  wire: {
    viewSchema: weiViewSchema,
    view: (state) => state,
  },
}

// ---------------------------------------------------------------------------
// Tools (model caller)
// ---------------------------------------------------------------------------
// The tool body records nothing itself: the framework appends tool/call
// before the body runs (dsh-agent-loop/lib/index.js:680-687) and the projection
// folds that event. The return value is only the model-facing confirmation.

const STRING_OUTPUT = {
  schema: { type: 'string' },
  render: (_args, value) => [{ type: 'text', text: String(value) }],
}

const topicAssignTool = {
  name: 'wei_topic_assign',
  description: 'Record a topic on the Wei panel of the current session.',
  parameters: {
    type: 'object',
    additionalProperties: false,
    properties: { title: { type: 'string', description: 'Topic title to record on the Wei panel.' } },
    required: ['title'],
  },
  output: STRING_OUTPUT,
  execute(args) {
    const title = readText(args.title)
    if (title === undefined) throw new Error('wei_topic_assign needs a non-empty title')
    return 'Topic recorded: ' + title
  },
}

const taskCreateTool = {
  name: 'wei_task_create',
  description: 'Create a task with a goal on the Wei panel. This spike records the task and does not start a subagent.',
  parameters: {
    type: 'object',
    additionalProperties: false,
    properties: {
      title: { type: 'string', description: 'Task title.' },
      goal: { type: 'string', description: 'What the task should achieve.' },
    },
    required: ['title', 'goal'],
  },
  output: STRING_OUTPUT,
  execute(args) {
    const title = readText(args.title)
    const goal = readText(args.goal)
    if (title === undefined) throw new Error('wei_task_create needs a non-empty title')
    if (goal === undefined) throw new Error('wei_task_create needs a non-empty goal')
    // TODO(spike): start a subagent here once tasks should run. The real
    // ctx.subagents.startActivation shape is documented in the file header.
    return 'Task recorded: ' + title + ' (goal: ' + goal + ')'
  },
}

const outputPublishTool = {
  name: 'wei_output_publish',
  description: 'Publish an output file on the Wei panel.',
  parameters: {
    type: 'object',
    additionalProperties: false,
    properties: {
      title: { type: 'string', description: 'Output title.' },
      path: { type: 'string', description: 'File path of the published output.' },
    },
    required: ['title', 'path'],
  },
  output: STRING_OUTPUT,
  execute(args) {
    const title = readText(args.title)
    const path = readText(args.path)
    if (title === undefined) throw new Error('wei_output_publish needs a non-empty title')
    if (path === undefined) throw new Error('wei_output_publish needs a non-empty path')
    return 'Output recorded: ' + title + ' (' + outputKindOf(path) + ')'
  },
}

// ---------------------------------------------------------------------------
// Commands (UI caller)
// ---------------------------------------------------------------------------
// Command handlers return { kind, text } (dsh-commands/README.zh.md section
// 注册命令; normalizeResult in lib/index.js:200-231). recordInput stays at its
// true default so command/run.args keeps the JSON payload the projection folds.

const topicCommand = {
  name: 'wei-topic',
  description: 'Record a topic on the Wei panel.',
  input: { hint: '{"title":"Release notes"}' },
  handler: ({ rawInput }) => {
    const args = parseJsonObject(rawInput)
    if (args === undefined) return { kind: 'error', text: 'Expected one JSON object, for example {"title":"Release notes"}.' }
    const record = deriveRecord('topic', args)
    if (record === undefined) return { kind: 'error', text: 'Add a title to record a topic.' }
    return { kind: 'success', text: 'Topic recorded: ' + record.title }
  },
}

const taskCommand = {
  name: 'wei-task',
  description: 'Create a task with a goal on the Wei panel.',
  input: { hint: '{"title":"Ship the spike","goal":"Prove the data path"}' },
  handler: ({ rawInput }) => {
    const args = parseJsonObject(rawInput)
    if (args === undefined) return { kind: 'error', text: 'Expected one JSON object, for example {"title":"Ship the spike","goal":"Prove the data path"}.' }
    const record = deriveRecord('task', args)
    if (record === undefined) return { kind: 'error', text: 'Add a title to create a task.' }
    return { kind: 'success', text: 'Task recorded: ' + record.title }
  },
}

const outputCommand = {
  name: 'wei-output',
  description: 'Publish an output file on the Wei panel.',
  input: { hint: '{"title":"Spike report","path":"spike/report.md"}' },
  handler: ({ rawInput }) => {
    const args = parseJsonObject(rawInput)
    if (args === undefined) return { kind: 'error', text: 'Expected one JSON object, for example {"title":"Spike report","path":"spike/report.md"}.' }
    const record = deriveRecord('output', args)
    if (record === undefined) return { kind: 'error', text: 'Add a title and a path to publish an output.' }
    return { kind: 'success', text: 'Output recorded: ' + record.title }
  },
}

// ---------------------------------------------------------------------------
// Plugin entry
// ---------------------------------------------------------------------------

/**
 * Register the projection, tools, and commands on whichever of the three
 * services this profile composes. Each ctx.inject call waits for its
 * dependency and owns the registrations it makes, so a profile without one of
 * them (a headless shell, for example) simply does not activate that part.
 *
 * @param {import('@deepseek-ai/cordis').Context} ctx - Host plugin context.
 */
export function apply(ctx) {
  ctx.inject(['sessionProjections'], (projectionCtx) => {
    projectionCtx.sessionProjections.register(weiProjectionDefinition)
  })

  ctx.inject(['tools'], (toolCtx) => {
    toolCtx.tools.register(topicAssignTool)
    toolCtx.tools.register(taskCreateTool)
    toolCtx.tools.register(outputPublishTool)
  })

  ctx.inject(['commands'], (commandCtx) => {
    commandCtx.commands.register(topicCommand)
    commandCtx.commands.register(taskCommand)
    commandCtx.commands.register(outputCommand)
  })
}
