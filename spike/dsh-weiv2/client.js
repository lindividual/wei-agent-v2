window.__ModuleLoader__.load({
  id: '@local/wei-v2-spike',
  /**
   * Wei V2 spike: client half.
   *
   * Contract: pure JS (no JSX, no build step), only require('react').
   * Loader/factory shape copied from the shipped template
   *   dsh-agent-preset/skills/cordis-plugin-development/templates/decoration/client.js
   * ("The browser artifact registers a lazy factory whose id equals the package
   * name") and from every shipped bundle, e.g.
   *   dsh-client-ui-plugin-manager/lib/client.js:1-3.
   *
   * Every harness API used below is cited at the call site as file:line.
   */
  factory(require) {
    const React = require('react');
    const h = React.createElement;

    //#region contract constants -------------------------------------------------

    /** Projection key the Host half folds (data contract). Read via
     *  projectionsBySession[sessionId].values['wei']; shape:
     *  SessionProjectionSnapshot (dsh-cordis-client-runner/lib/client.js:2173-2174). */
    const PROJECTION_KEY = 'wei';

    /** Locale namespace owned by this plugin. Unique per (ns, locale) or
     *  registration throws (dsh-client-locale/lib/client.js:1395). */
    const NS = 'wei.v2.spike';

    /** Command names confirmed by the Lead: one operation, two callers
     *  (model calls wei_* tools, UI calls these /wei-* commands). */
    const COMMANDS = {
      topic: '/wei-topic',
      task: '/wei-task',
      output: '/wei-output',
    };

    /** Locale suffixes for the per-kind empty state; the actionable body
     *  interpolates COMMANDS[kind], so a command rename is one edit. */
    const EMPTY_COPY = {
      topic: { label: 'topics' },
      task: { label: 'tasks' },
      output: { label: 'outputs' },
    };

    /** Sidebar row ids ARE the main panel keys: "Each list id addresses the
     *  matching main panel" (/tmp/dsh-slot-catalog.json, sidebar.panellist doc).
     *  Sidebar order starts at 300 as agreed in the shared contract. */
    const PANELS = [
      { id: 'wei.brief', kind: 'brief', order: 300, labelKey: 'panel.brief' },
      { id: 'wei.topic', kind: 'topic', order: 310, labelKey: 'panel.topic' },
      { id: 'wei.task', kind: 'task', order: 320, labelKey: 'panel.task' },
      { id: 'wei.output', kind: 'output', order: 330, labelKey: 'panel.output' },
    ];

    /** shell.overlay drawer entry id (catalog: shell.overlay is a list). */
    const DRAWER_ID = 'wei.drawer';

    //#region dictionaries -------------------------------------------------------
    /** Both built-in locales are required by the typed register form
     *  ("every shipped locale is required", dsh-cordis-client-runner
     *  SERVICE_API locale.register; LOCALE_IDS = ['zh','en'] at
     *  dsh-client-locale/lib/client.js:922). */
    const zh = {
      'panel.brief': '简报',
      'panel.topic': '主题',
      'panel.task': '任务',
      'panel.output': '输出',
      'page.brief.title': '简报',
      'page.topic.title': '主题',
      'page.task.title': '任务',
      'page.output.title': '输出',
      'page.expand': '展开对话',
      'page.count.one': '{count} 条',
      'page.count.other': '{count} 条',
      'page.generatedAt': '生成于 {time}',
      'page.noSession.title': '没有选中的会话',
      'page.noSession.body': '先在左侧选择一个会话，再回到这里。',
      'page.loading': '正在读取…',
      'page.error.title': '读取失败',
      'page.error.body': '{message}',
      'page.retry': '重试',
      'page.empty.topics': '还没有主题',
      'page.empty.topics.body': '在下方输入 {command} {"title":"…"} 指派一个。',
      'page.empty.tasks': '还没有任务',
      'page.empty.tasks.body': '在下方输入 {command} {"title":"…"} 创建。',
      'page.empty.outputs': '还没有输出',
      'page.empty.outputs.body': '在下方输入 {command} {"title":"…","path":"…"} 发布。',
      'page.empty.brief': '还没有简报',
      'page.empty.brief.body': '创建主题、任务或输出后，这里会更新。',
      'page.empty.recent': '还没有对话内容。',
      'page.lead.topic': '本会话的主题，由 /wei-topic 或模型调用 wei_topic_assign 写入。',
      'page.lead.task': '本会话的任务，由 /wei-task 或模型调用 wei_task_create 写入。',
      'page.lead.output': '本会话已发布的输出，由 /wei-output 或模型调用 wei_output_publish 写入。',
      'page.lead.brief': '宿主根据本会话的主题、任务与输出生成。',
      'status.open': '进行中',
      'status.done': '完成',
      'status.queued': '排队',
      'status.running': '进行中',
      'composer.placeholder': '输入消息，或以 / 开头的命令',
      'composer.send': '发送',
      'composer.sending': '发送中…',
      'composer.label': '消息',
      'composer.targetName': '发送到：{name}',
      'composer.hint': '以 / 开头的行按命令执行；其它内容作为普通消息发出。',
      'composer.noSession': '先在左侧选择一个会话，再发送。',
      'composer.blocked': '没有会话时可发送的目标',
      'drawer.title': '对话',
      'drawer.lead': '最近 {count} 条',
      'drawer.back': '回到会话',
      'drawer.close': '关闭',
      'drawer.empty': '还没有对话内容。',
      'role.user': '你',
      'role.assistant': '助手',
    };
    const en = {
      'panel.brief': 'Brief',
      'panel.topic': 'Topics',
      'panel.task': 'Tasks',
      'panel.output': 'Outputs',
      'page.brief.title': 'Brief',
      'page.topic.title': 'Topics',
      'page.task.title': 'Tasks',
      'page.output.title': 'Outputs',
      'page.expand': 'Open conversation',
      'page.count.one': '{count} item',
      'page.count.other': '{count} items',
      'page.generatedAt': 'Generated {time}',
      'page.noSession.title': 'No session selected',
      'page.noSession.body': 'Select a session in the sidebar, then return here.',
      'page.loading': 'Loading…',
      'page.error.title': 'Could not load',
      'page.error.body': '{message}',
      'page.retry': 'Retry',
      'page.empty.topics': 'No topics yet',
      'page.empty.topics.body': 'Type {command} {"title":"…"} below to assign one.',
      'page.empty.tasks': 'No tasks yet',
      'page.empty.tasks.body': 'Type {command} {"title":"…"} below to create one.',
      'page.empty.outputs': 'No outputs yet',
      'page.empty.outputs.body': 'Type {command} {"title":"…","path":"…"} below to publish one.',
      'page.empty.brief': 'No brief yet',
      'page.empty.brief.body': 'It updates after topics, tasks or outputs are created.',
      'page.empty.recent': 'No conversation content yet.',
      'page.lead.topic': 'Topics for this session, written by /wei-topic or the wei_topic_assign tool.',
      'page.lead.task': 'Tasks for this session, written by /wei-task or the wei_task_create tool.',
      'page.lead.output': 'Outputs published for this session, written by /wei-output or the wei_output_publish tool.',
      'page.lead.brief': 'Generated by the host from this session’s topics, tasks and outputs.',
      'status.open': 'Open',
      'status.done': 'Done',
      'status.queued': 'Queued',
      'status.running': 'Running',
      'composer.placeholder': 'Message, or a command starting with /',
      'composer.send': 'Send',
      'composer.sending': 'Sending…',
      'composer.label': 'Message',
      'composer.targetName': 'To {name}',
      'composer.hint': 'A line starting with / runs as a command; anything else is sent as a message.',
      'composer.noSession': 'Select a session in the sidebar before sending.',
      'composer.blocked': 'No session to send to',
      'drawer.title': 'Conversation',
      'drawer.lead': 'Latest {count}',
      'drawer.back': 'Back to conversation',
      'drawer.close': 'Close',
      'drawer.empty': 'No conversation content yet.',
      'role.user': 'You',
      'role.assistant': 'Assistant',
    };

    //#region styles -------------------------------------------------------------
    /** Styles are registered inside apply() with ctx.effect and removed on
     *  unload — the pattern ui-plugin.md prescribes ("Register styles, timers,
     *  listeners and other resources inside apply with ctx.effect"). Class
     *  prefix is unique per plugin. Only --dsw-alias-* / --dsw-font-* tokens and
     *  system font sizes are used (tokens defined at
     *  dsh-client-ui-theme/lib/client.js:1413 and :1425). */
    const CSS = [
      '.wei-v2-page{display:flex;flex-direction:column;box-sizing:border-box;width:100%;height:100%;min-height:0;overflow:hidden;color:var(--dsw-alias-label-primary);background:var(--dsw-alias-bg-base);font:var(--dsw-font-base-16)}',
      '.wei-v2-scroll{flex:1;min-height:0;overflow:auto;scrollbar-gutter:stable}',
      '.wei-v2-content{box-sizing:border-box;max-width:960px;margin:0 auto;padding:24px clamp(24px,4vw,48px) 40px}',
      '.wei-v2-heading{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;margin:0 0 16px}',
      '.wei-v2-heading h1{margin:0;font:var(--dsw-font-l-20)}',
      '.wei-v2-heading-actions{display:flex;align-items:center;gap:8px;flex:none}',
      '.wei-v2-btn{display:inline-flex;align-items:center;gap:6px;font:var(--dsw-font-xs-13);color:var(--dsw-alias-label-secondary);background:0 0;border:.5px solid var(--dsw-alias-border-l3);border-radius:10px;padding:5px 12px;cursor:pointer}',
      '.wei-v2-btn:hover{background:var(--dsw-alias-interactive-bg-hover);color:var(--dsw-alias-label-primary)}',
      '.wei-v2-btn:focus-visible{outline:2px solid var(--dsw-focus-ring-color);outline-offset:2px}',
      '.wei-v2-btn[disabled]{opacity:.5;cursor:default}',
      '.wei-v2-btn-primary{color:var(--dsw-alias-label-primary-inverted);background:var(--dsw-alias-button-primary-fill);border-color:transparent}',
      '.wei-v2-btn-primary:hover{background:var(--dsw-alias-button-primary-hover);color:var(--dsw-alias-label-primary-foreground)}',
      '.wei-v2-lead{margin:0 0 16px;color:var(--dsw-alias-label-tertiary);font:var(--dsw-font-xs-13);overflow-wrap:anywhere}',
      '.wei-v2-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:2px}',
      '.wei-v2-row{display:flex;align-items:flex-start;gap:12px;padding:8px;border-radius:12px}',
      '.wei-v2-row:hover{background:var(--dsw-alias-interactive-bg-hover)}',
      '.wei-v2-row-main{flex:1;min-width:0;display:flex;flex-direction:column}',
      '.wei-v2-row-title{font-weight:500;line-height:24px;overflow-wrap:anywhere}',
      '.wei-v2-row-id{color:var(--dsw-alias-label-caption);font:var(--dsw-font-xxs-12);overflow-wrap:anywhere}',
      '.wei-v2-meta{color:var(--dsw-alias-label-tertiary);font:var(--dsw-font-xxs-12);white-space:nowrap}',
      '.wei-v2-badge{flex:none;font:var(--dsw-font-xxs-12);padding:1px 8px;border-radius:9px;color:var(--dsw-alias-label-secondary);background:var(--dsw-alias-bg-layer-2);border:.5px solid var(--dsw-alias-border-l3)}',
      '.wei-v2-badge[data-state="done"]{color:var(--dsw-alias-state-success-primary);border-color:var(--dsw-alias-state-success-primary)}',
      '.wei-v2-badge[data-state="running"]{color:var(--dsw-alias-state-warn-primary);border-color:var(--dsw-alias-state-warn-primary)}',
      '.wei-v2-badge[data-state="open"]{color:var(--dsw-alias-state-business-primary);border-color:var(--dsw-alias-state-business-primary)}',
      '.wei-v2-empty{display:flex;flex-direction:column;align-items:center;text-align:center;gap:8px;padding:56px 24px;color:var(--dsw-alias-label-tertiary)}',
      '.wei-v2-empty-title{margin:0;color:var(--dsw-alias-label-secondary);font:var(--dsw-font-base-strong-16)}',
      '.wei-v2-empty-body{margin:0;max-width:52ch;font:var(--dsw-font-xs-13);overflow-wrap:anywhere}',
      '.wei-v2-code{font-family:var(--ds-font-family-code,ui-monospace,SFMono-Regular,Menlo,monospace);font-size:12px;line-height:18px;background:var(--dsw-alias-markdown-inline-code);border-radius:6px;padding:1px 6px;color:var(--dsw-alias-label-secondary);overflow-wrap:anywhere}',
      '.wei-v2-brief{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:6px}',
      '.wei-v2-brief li{display:flex;gap:8px;line-height:24px;overflow-wrap:anywhere}',
      '.wei-v2-brief li:before{content:"•";color:var(--dsw-alias-label-caption);flex:none}',
      '.wei-v2-crash{margin:16px;padding:12px 14px;border-radius:10px;border:.5px solid var(--dsw-alias-state-error-primary);color:var(--dsw-alias-label-secondary);font:var(--dsw-font-xs-13);overflow-wrap:anywhere}',
      '.wei-v2-crash strong{display:block;margin-bottom:4px;color:var(--dsw-alias-state-error-primary);font:var(--dsw-font-xs-strong-13)}',
      '.wei-v2-crash pre{margin:6px 0 0;white-space:pre-wrap;font:var(--dsw-font-xxs-12)}',
      '.wei-v2-composer{box-sizing:border-box;display:flex;flex-direction:column;gap:6px;padding:10px clamp(16px,3vw,32px) 12px;border-top:.5px solid var(--dsw-alias-border-l3);background:var(--dsw-alias-bg-base);color:var(--dsw-alias-label-primary);font:var(--dsw-font-base-16)}',
      '.wei-v2-composer-row{display:flex;align-items:flex-end;gap:10px;width:100%;max-width:960px;margin:0 auto}',
      '.wei-v2-composer textarea{box-sizing:border-box;flex:1;min-width:0;min-height:36px;max-height:120px;resize:none;font:inherit;line-height:22px;padding:7px 12px;border-radius:12px;color:var(--dsw-alias-label-primary);background:var(--dsw-specific-input-major);border:.5px solid var(--dsw-alias-border-l2)}',
      '.wei-v2-composer textarea::placeholder{color:var(--dsw-alias-label-caption)}',
      '.wei-v2-composer textarea:focus-visible{outline:2px solid var(--dsw-focus-ring-color);outline-offset:1px}',
      '.wei-v2-composer-meta{display:flex;flex-wrap:wrap;align-items:center;gap:4px 12px;width:100%;max-width:960px;margin:0 auto;color:var(--dsw-alias-label-tertiary);font:var(--dsw-font-xxs-12)}',
      '.wei-v2-composer-target{max-width:40ch;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
      '.wei-v2-composer-notice{margin:0;font:var(--dsw-font-xxs-12);overflow-wrap:anywhere}',
      '.wei-v2-composer-notice[data-tone="error"]{color:var(--dsw-alias-state-error-primary)}',
      '.wei-v2-composer-notice[data-tone="ok"]{color:var(--dsw-alias-state-success-primary)}',
      '.wei-v2-drawer-layer{position:absolute;inset:0;display:flex;justify-content:flex-end}',
      '.wei-v2-drawer-mask{position:absolute;inset:0;border:0;padding:0;margin:0;background:var(--dsw-alias-bg-mask-1);cursor:default}',
      '.wei-v2-drawer{position:relative;display:flex;flex-direction:column;width:min(420px,100%);height:100%;background:var(--dsw-alias-bg-base);border-left:.5px solid var(--dsw-alias-border-l3);box-shadow:var(--dsw-elevation-panel);outline:none}',
      '.wei-v2-drawer:focus-visible{outline:none}',
      '.wei-v2-drawer-head{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:16px 20px;border-bottom:.5px solid var(--dsw-alias-border-l3)}',
      '.wei-v2-drawer-title{margin:0;font:var(--dsw-font-base-strong-16)}',
      '.wei-v2-drawer-body{flex:1;min-height:0;overflow:auto;padding:16px 20px;display:flex;flex-direction:column;gap:14px}',
      '.wei-v2-drawer-foot{display:flex;justify-content:flex-end;gap:8px;padding:12px 20px;border-top:.5px solid var(--dsw-alias-border-l3)}',
      '.wei-v2-msg{display:flex;flex-direction:column;gap:2px}',
      '.wei-v2-msg-role{font:var(--dsw-font-xxs-12);color:var(--dsw-alias-label-tertiary)}',
      '.wei-v2-msg-text{margin:0;white-space:pre-wrap;overflow-wrap:anywhere;line-height:24px}',
      '@media (prefers-reduced-motion: no-preference){.wei-v2-drawer{animation:wei-v2-drawer-in .16s ease-out}}',
      '@keyframes wei-v2-drawer-in{from{transform:translateX(12px);opacity:.6}to{transform:none;opacity:1}}',
    ].join('');

    function injectStyles() {
      if (typeof document === 'undefined') return () => {};
      const tagId = '@local/wei-v2-spike/client.css';
      if (document.querySelector('style[data-plugin-css="' + tagId + '"]') !== null) return () => {};
      const tag = document.createElement('style');
      tag.dataset.plugin = '@local/wei-v2-spike';
      tag.dataset.pluginCss = tagId;
      tag.textContent = CSS;
      document.head.appendChild(tag);
      return () => {
        tag.remove();
      };
    }

    //#region small utilities ----------------------------------------------------
    /** A minimal observable for state shared across slot boundaries (the page's
     *  "展开对话" button and the shell.overlay drawer live in different slot
     *  trees). Shipped code uses @deepseek-ai/dsh-client-store for this, which
     *  this spike may not require; useSyncExternalStore is plain React and is
     *  used by shipped bundles too (dsh-client-ui-input-trigger/lib/client.js:1694). */
    function createStore(initial) {
      let value = initial;
      const listeners = new Set();
      return {
        get: () => value,
        set: (next) => {
          if (Object.is(value, next)) return;
          value = next;
          for (const listener of Array.from(listeners)) {
            try {
              listener();
            } catch (error) {
              console.error('[wei-v2-spike] store listener failed', error);
            }
          }
        },
        subscribe: (listener) => {
          listeners.add(listener);
          return () => {
            listeners.delete(listener);
          };
        },
      };
    }

    function asArray(value) {
      return Array.isArray(value) ? value : [];
    }

    function asText(value) {
      return typeof value === 'string' ? value : '';
    }

    /** Locale translate with a total fallback: a broken dictionary must not
     *  blank a slot. t(key, params) interpolates {name} — see
     *  dsh-client-locale/lib/client.js:1417-1427. */
    function makeT(props) {
      const t = props !== undefined && props !== null ? props.t : undefined;
      if (typeof t === 'function') return t;
      return (key) => key;
    }

    function countKey(count) {
      return count === 1 ? 'page.count.one' : 'page.count.other';
    }

    function formatTimestamp(value) {
      if (typeof value === 'number' || typeof value === 'string') {
        const date = new Date(value);
        if (!Number.isNaN(date.getTime())) return date.toLocaleString();
      }
      return asText(value);
    }

    function describeFailure(error) {
      if (error === undefined || error === null) return 'unknown error';
      const message = asText(error.message);
      const code = asText(error.code);
      if (message !== '' && code !== '') return message + ' (' + code + ')';
      if (message !== '') return message;
      if (code !== '') return code;
      try {
        return String(error);
      } catch (nested) {
        return 'unknown error';
      }
    }

    function newRequestId() {
      try {
        if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') return crypto.randomUUID();
      } catch (error) {
        // fall through to the counter below
      }
      nextRequestId += 1;
      return 'wei-v2-' + Date.now().toString(36) + '-' + nextRequestId.toString(36);
    }
    let nextRequestId = 0;

    function browserTimeZone() {
      try {
        return Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
      } catch (error) {
        return 'UTC';
      }
    }

    function isRecord(value) {
      return value !== null && typeof value === 'object';
    }

    //#region current session + projection ---------------------------------------
    /** Last-resort selector hook when a slot did not hand down useSessions:
     *  same empty list state the store publishes before the first list read
     *  (SessionListState, dsh-cordis-client-runner/lib/client.js:2166). Keeping
     *  the panel visible beats blanking the slot. */
    const EMPTY_SESSION_LIST = { ids: [], byId: {}, phase: 'pending', projectionsBySession: {} };
    function useFallbackSessions(selector) {
      return selector(EMPTY_SESSION_LIST);
    }

    function resolveUseSessions(props) {
      return props !== undefined && props !== null && typeof props.useSessions === 'function' ? props.useSessions : useFallbackSessions;
    }

    function resolveUsePanelInfo(props) {
      if (props !== undefined && props !== null && typeof props.usePanelInfo === 'function') return props.usePanelInfo;
      return (selector) => selector({ activePanelId: null });
    }

    /** The root panel has no Session binding ("The reserved conversation key
     *  hosts the Conversation; other keys receive no Session binding" —
     *  /tmp/dsh-slot-catalog.json, main). Pick the most recently updated
     *  non-subagent Session instead: SessionListState +
     *  SessionSummary{id,displayTitle,updatedAt,origin,parentId,…} built at
     *  dsh-api-session-controller/lib/client.js:3585-3620 and :4148-4200.
     *  Subagent rows carry origin 'subagent' (:4200) and a parentId. */
    function pickCurrentSession(ids, byId) {
      let best;
      for (const id of asArray(ids)) {
        if (!isRecord(byId)) break;
        const summary = byId[id];
        if (!isRecord(summary)) continue;
        if (summary.origin === 'subagent') continue;
        if (summary.parentId !== undefined) continue;
        // A blank New Session row is newest right after a reload but has no
        // content; SessionSummary.blank exists for exactly this
        // (dsh-api-session-controller/lib/types/list.js:12).
        if (summary.blank === true) continue;
        const updatedAt = typeof summary.updatedAt === 'number' ? summary.updatedAt : 0;
        const bestUpdatedAt = best !== undefined && typeof best.updatedAt === 'number' ? best.updatedAt : -1;
        if (best === undefined || updatedAt > bestUpdatedAt) best = summary;
      }
      return best;
    }

    function normalizeTopics(value) {
      return asArray(value).map((item, index) => {
        const record = isRecord(item) ? item : {};
        const id = asText(record.id);
        const title = asText(record.title);
        return { id: id !== '' ? id : 'topic-' + index, title: title !== '' ? title : id !== '' ? id : '—', status: asText(record.status) };
      });
    }

    function normalizeTasks(value) {
      return asArray(value).map((item, index) => {
        const record = isRecord(item) ? item : {};
        const id = asText(record.id);
        const title = asText(record.title);
        return { id: id !== '' ? id : 'task-' + index, title: title !== '' ? title : id !== '' ? id : '—', status: asText(record.status) };
      });
    }

    function normalizeOutputs(value) {
      return asArray(value).map((item, index) => {
        const record = isRecord(item) ? item : {};
        const id = asText(record.id);
        const title = asText(record.title);
        return {
          id: id !== '' ? id : 'output-' + index,
          title: title !== '' ? title : id !== '' ? id : '—',
          status: '',
          kind: asText(record.kind),
        };
      });
    }

    function normalizeBrief(value) {
      if (!isRecord(value)) return { generatedAt: '', lines: [] };
      return {
        generatedAt: formatTimestamp(value.generatedAt),
        lines: asArray(value.lines).filter((line) => typeof line === 'string' && line !== ''),
      };
    }

    function normalizeRecent(value) {
      return asArray(value).map((item, index) => {
        const record = isRecord(item) ? item : {};
        const id = asText(record.id);
        return {
          id: id !== '' ? id : 'recent-' + index,
          role: asText(record.role),
          text: asText(record.text),
        };
      });
    }

    /**
     * Read the Wei projection for the current Session and keep it warm.
     * - useSessions / SnapshotSelectorHook<SessionListState> are standard props
     *   for every root-scoped slot (/tmp/dsh-slot-catalog.json standardProps;
     *   hook type dsh-cordis-client-runner SessionListState:2166).
     * - Projections are read for the parent Session of the list
     *   (dsh-api-session-controller/lib/client.js:3177 refreshProjections →
     *   remote.session.projections at :3191); call it on mount so a panel
     *   opened before the Conversation still gets values.
     */
    function useWeiProjection(useSessions, api, enabled) {
      const ids = useSessions((state) => state.ids);
      const byId = useSessions((state) => state.byId);
      const projections = useSessions((state) => state.projectionsBySession);
      const session = React.useMemo(() => pickCurrentSession(ids, byId), [ids, byId]);
      const sessionId = session !== undefined ? session.id : undefined;

      const active = enabled !== false;
      React.useEffect(() => {
        // Only the surface that is actually showing Wei data asks the Host for
        // projections, so mounting the shell-level seats does not add reads to
        // every Session switch in unrelated panels.
        if (!active || sessionId === undefined) return undefined;
        let cancelled = false;
        Promise.resolve(api.refreshProjections(sessionId)).catch((error) => {
          if (cancelled) return;
          // The failure is already visible through snapshot.state === 'error'
          // (dsh-api-session-controller/lib/client.js:3219); keep the console
          // trail for the spike.
          console.warn('[wei-v2-spike] projection refresh failed', error);
        });
        return () => {
          cancelled = true;
        };
      }, [active, sessionId, api]);

      const snapshot = sessionId !== undefined && isRecord(projections) ? projections[sessionId] : undefined;
      let view;
      try {
        view = isRecord(snapshot) && isRecord(snapshot.values) ? snapshot.values[PROJECTION_KEY] : undefined;
      } catch (error) {
        view = undefined;
      }
      return {
        session,
        sessionId,
        snapshot,
        view: isRecord(view) ? view : undefined,
        state: isRecord(snapshot) ? asText(snapshot.state) : 'idle',
        error: isRecord(snapshot) ? snapshot.error : undefined,
      };
    }

    //#region host write channels ------------------------------------------------
    /**
     * Build the two write channels the UI is allowed to use. Both are the
     * shipped paths; the spike deliberately verifies them:
     *
     * 1. Plain user message — ISession.prompt(content, mode, signal, requestId)
     *    declared at dsh-cordis-client-runner/lib/client.js:1918 (ISession); the
     *    Conversation's own
     *    submit goes through it (dsh-client-ui-conversation/lib/client.js:4737).
     *    Reach the live Session through ctx.sessions.binding(id).session
     *    (SERVICE_API sessions 'binding(id)' ; impl
     *    dsh-api-session-controller/lib/client.js:4056-4058). With no retained
     *    generation, fall back to the wire call the binding itself makes:
     *    ctx.remote.session.prompt({requestId,sessionId,mode,content,clientTimeZone},
     *    signal) — dsh-api-session-controller/lib/client.js:2344-2362, wire
     *    'session/prompt' at dsh-api-remotes/lib/client.js:19445
     *    (source packages/api/session-controller/src/index.ts:548).
     *
     * 2. Slash command — ctx.remote.commands.execute(agentId, line, attachments)
     *    returns undefined for an unparsable/unknown line; an admitted command
     *    durably logs command/run + command/done (wire 'commands/execute',
     *    dsh-api-remotes/lib/client.js:1258-1266). Call sites:
     *    dsh-client-ui-plan/lib/client.js:704 and
     *    dsh-client-ui-commands/lib/client.js:1718.
     */
    function createApi(ctx) {
      const drawerStore = createStore(false);

      async function sendMessage(sessionId, text) {
        const content = [{ type: 'text', text: text }];
        let binding;
        try {
          binding = typeof ctx.sessions.binding === 'function' ? ctx.sessions.binding(sessionId) : undefined;
        } catch (error) {
          binding = undefined;
        }
        try {
          if (isRecord(binding) && isRecord(binding.session) && typeof binding.session.prompt === 'function') {
            const result = await binding.session.prompt(content, 'queue');
            return isRecord(result) && result.ok === true ? { ok: true } : { ok: false, message: describeFailure(isRecord(result) ? result.error : result) };
          }
          const result = await ctx.remote.session.prompt(
            {
              requestId: newRequestId(),
              sessionId: sessionId,
              mode: 'queue',
              content: content,
              clientTimeZone: browserTimeZone(),
            },
            undefined,
          );
          return isRecord(result) && result.ok === true ? { ok: true } : { ok: false, message: describeFailure(isRecord(result) ? result.error : result) };
        } catch (error) {
          return { ok: false, message: describeFailure(error) };
        }
      }

      async function executeCommand(sessionId, line) {
        try {
          const result = await ctx.remote.commands.execute(sessionId, line, []);
          if (!isRecord(result)) return { ok: false, message: 'command.execute returned no result' };
          if (result.ok !== true) return { ok: false, message: describeFailure(result.error) };
          const value = result.value;
          if (value === undefined || value === null) return { ok: false, message: 'unknown command: ' + line };
          const outcome = isRecord(value) ? value.result : undefined;
          if (!isRecord(outcome)) return { ok: true };
          if (outcome.kind === 'error') return { ok: false, message: asText(outcome.text) !== '' ? asText(outcome.text) : 'command failed' };
          const text = asText(outcome.text);
          return text !== '' ? { ok: true, message: text } : { ok: true };
        } catch (error) {
          return { ok: false, message: describeFailure(error) };
        }
      }

      return {
        drawer: {
          get: () => drawerStore.get(),
          subscribe: (listener) => drawerStore.subscribe(listener),
          open: () => drawerStore.set(true),
          close: () => drawerStore.set(false),
        },
        /** "回到会话": selectPanel(null) shows the Conversation — API catalog
         *  'selectPanel(panelId: MainPanelId | null): void', null "to show the
         *  Conversation" (dsh-cordis-client-runner/lib/client.js:1132), impl
         *  dsh-client-ui-layout/lib/client.js:468-471. */
        openConversation: () => {
          drawerStore.set(false);
          ctx.layout.selectPanel(null);
        },
        refreshProjections: (sessionId) => ctx.sessions.refreshProjections(sessionId),
        sendMessage: sendMessage,
        executeCommand: executeCommand,
      };
    }

    //#region crash containment --------------------------------------------------
    /** A throwing occupant blanks its slot, so every registration below is
     *  wrapped in this boundary; submit/refresh failures are also caught inside
     *  the components (the shared factory's error contract). */
    class WeiBoundary extends React.Component {
      constructor(props) {
        super(props);
        this.state = { error: null };
      }
      static getDerivedStateFromError(error) {
        return { error: error };
      }
      componentDidCatch(error, info) {
        console.error('[wei-v2-spike] component failed', this.props.label, error, info);
      }
      render() {
        if (this.state.error !== null) {
          const message = this.state.error instanceof Error ? this.state.error.message : String(this.state.error);
          return h(
            'div',
            { className: 'wei-v2-crash', role: 'alert', 'data-wei-crash': this.props.label },
            h('strong', null, '面板无法显示 / Panel unavailable'),
            '刷新页面可重试。Reload the page to retry.',
            h('pre', null, message),
          );
        }
        return this.props.children;
      }
    }

    function guarded(Component, label) {
      function WeiGuarded(props) {
        return h(WeiBoundary, { label: label }, h(Component, props));
      }
      WeiGuarded.displayName = 'WeiGuarded(' + label + ')';
      return WeiGuarded;
    }

    //#region shared UI pieces ---------------------------------------------------
    /** Statuses the Host contract defines: open/done for topics, queued/running/
     *  done for tasks (shared data contract). Anything else renders verbatim
     *  instead of leaking a raw locale key. */
    const KNOWN_STATUSES = ['open', 'done', 'queued', 'running'];

    function StatusBadge({ status, t }) {
      const state = status !== '' ? status : 'unknown';
      const label = KNOWN_STATUSES.indexOf(status) >= 0 ? t('status.' + status) : status !== '' ? status : '—';
      return h('span', { className: 'wei-v2-badge', 'data-state': state }, label);
    }

    function EmptyState({ title, body, icon, action }) {
      return h(
        'div',
        { className: 'wei-v2-empty' },
        icon !== undefined ? icon : null,
        h('p', { className: 'wei-v2-empty-title' }, title),
        body !== undefined && body !== null && body !== '' ? h('p', { className: 'wei-v2-empty-body' }, body) : null,
        action !== undefined && action !== null ? action : null,
      );
    }

    function PageShell({ title, kind, sessionId, state, count, api, t, children }) {
      return h(
        'section',
        {
          className: 'wei-v2-page',
          'data-wei-page': kind,
          'data-wei-session': sessionId !== undefined ? String(sessionId) : '',
          'data-wei-projection-state': state,
        },
        h(
          'div',
          { className: 'wei-v2-scroll' },
          h(
            'div',
            { className: 'wei-v2-content' },
            h(
              'header',
              { className: 'wei-v2-heading' },
              h('h1', null, title),
              h(
                'div',
                { className: 'wei-v2-heading-actions' },
                h('span', { className: 'wei-v2-meta', 'data-wei-count': String(count) }, t(countKey(count), { count: count })),
                h(
                  'button',
                  { type: 'button', className: 'wei-v2-btn', onClick: () => api.drawer.open(), 'data-wei-action': 'expand' },
                  t('page.expand'),
                ),
              ),
            ),
            children,
          ),
        ),
      );
    }

    //#region pages --------------------------------------------------------------
    function WeiPanelPage(props) {
      const t = makeT(props);
      const kind = asText(props.kind);
      const api = props.api;
      const data = useWeiProjection(resolveUseSessions(props), api, true);
      const view = data.view;

      const title = t('page.' + kind + '.title');
      const shared = {
        title: title,
        kind: kind,
        sessionId: data.sessionId,
        state: data.state,
        api: api,
        t: t,
      };

      if (data.sessionId === undefined) {
        return h(PageShell, { ...shared, count: 0 }, h(EmptyState, { title: t('page.noSession.title'), body: t('page.noSession.body') }));
      }

      if (data.state === 'error') {
        return h(
          PageShell,
          { ...shared, count: 0 },
          h(EmptyState, {
            title: t('page.error.title'),
            body: t('page.error.body', { message: describeFailure(data.error) }),
            action: h(
              'button',
              {
                type: 'button',
                className: 'wei-v2-btn',
                onClick: () => {
                  Promise.resolve(api.refreshProjections(data.sessionId)).catch((error) => {
                    console.warn('[wei-v2-spike] projection retry failed', error);
                  });
                },
              },
              t('page.retry'),
            ),
          }),
        );
      }

      if (view === undefined) {
        return h(PageShell, { ...shared, count: 0 }, h(EmptyState, { title: t('page.loading') }));
      }

      if (kind === 'brief') {
        const brief = normalizeBrief(view.brief);
        const count = brief.lines.length;
        return h(
          PageShell,
          { ...shared, count: count },
          h('p', { className: 'wei-v2-lead' }, t('page.lead.brief')),
          brief.generatedAt !== ''
            ? h('p', { className: 'wei-v2-lead', 'data-wei-generated-at': brief.generatedAt }, t('page.generatedAt', { time: brief.generatedAt }))
            : null,
          count === 0
            ? h(EmptyState, { title: t('page.empty.brief'), body: t('page.empty.brief.body') })
            : h(
                'ul',
                { className: 'wei-v2-brief' },
                brief.lines.map((line, index) => h('li', { key: 'brief-' + index }, line)),
              ),
        );
      }

      const items = kind === 'topic' ? normalizeTopics(view.topics) : kind === 'task' ? normalizeTasks(view.tasks) : normalizeOutputs(view.outputs);
      const lead = t('page.lead.' + kind);
      return h(
        PageShell,
        { ...shared, count: items.length },
        h('p', { className: 'wei-v2-lead' }, lead),
        items.length === 0
          ? h(EmptyState, {
              title: t('page.empty.' + EMPTY_COPY[kind].label),
              body: t('page.empty.' + EMPTY_COPY[kind].label + '.body', { command: COMMANDS[kind] }),
            })
          : h(
              'ul',
              { className: 'wei-v2-list' },
              items.map((item) =>
                h(
                  'li',
                  { key: item.id, className: 'wei-v2-row', 'data-wei-id': item.id, 'data-wei-status': item.status },
                  item.kind !== undefined && item.kind !== ''
                    ? h('span', { className: 'wei-v2-badge', 'data-state': 'kind' }, item.kind)
                    : null,
                  h(
                    'span',
                    { className: 'wei-v2-row-main' },
                    h('span', { className: 'wei-v2-row-title' }, item.title),
                    h('span', { className: 'wei-v2-row-id' }, item.id),
                  ),
                  item.status !== '' ? h(StatusBadge, { status: item.status, t: t }) : null,
                ),
              ),
            ),
      );
    }

    //#region composer (shell.bottom) -------------------------------------------
    /**
     * One composer for every wei.* panel. shell.bottom is a root-scoped single
     * slot: "Its rendered height reduces the columns' available height; empty
     * content reserves no space" (/tmp/dsh-slot-catalog.json shell.bottom), so
     * returning null for other panels reserves nothing. The occupant stays
     * mounted across panel navigation, which is why visibility is derived from
     * usePanelInfo instead of mount identity (hooks run before the early
     * return).
     */
    function WeiComposer(props) {
      const t = makeT(props);
      const api = props.api;
      const usePanelInfo = resolveUsePanelInfo(props);
      const panelId = usePanelInfo((info) => info.activePanelId);
      const panelText = panelId === null || panelId === undefined ? '' : String(panelId);
      const visible = panelText.indexOf('wei.') === 0;
      const data = useWeiProjection(resolveUseSessions(props), api, visible);
      const [draft, setDraft] = React.useState('');
      const [pending, setPending] = React.useState(false);
      const [notice, setNotice] = React.useState(null);
      const aliveRef = React.useRef(true);
      const composingRef = React.useRef(false);

      React.useEffect(() => {
        aliveRef.current = true;
        return () => {
          aliveRef.current = false;
        };
      }, []);

      const sessionId = data.sessionId;
      const trimmed = draft.trim();
      const disabled = pending || trimmed === '' || sessionId === undefined;
      const targetTitle =
        data.session !== undefined
          ? data.session.displayTitle !== undefined && data.session.displayTitle !== ''
            ? data.session.displayTitle
            : String(data.session.id)
          : '';

      const submit = () => {
        if (disabled) return;
        const line = trimmed;
        setPending(true);
        setNotice(null);
        const run = line.charAt(0) === '/' ? api.executeCommand(sessionId, line) : api.sendMessage(sessionId, line);
        run.then(
          (outcome) => {
            if (!aliveRef.current) return;
            setPending(false);
            if (outcome.ok === true) {
              setDraft('');
              setNotice(outcome.message !== undefined ? { tone: 'ok', text: outcome.message } : null);
            } else {
              setNotice({ tone: 'error', text: outcome.message });
            }
          },
          (error) => {
            if (!aliveRef.current) return;
            setPending(false);
            setNotice({ tone: 'error', text: describeFailure(error) });
          },
        );
      };

      if (!visible) return null;

      return h(
        'form',
        {
          className: 'wei-v2-composer',
          'data-wei-composer': panelText,
          'data-wei-composer-session': sessionId !== undefined ? String(sessionId) : '',
          onSubmit: (event) => {
            event.preventDefault();
            submit();
          },
        },
        h(
          'div',
          { className: 'wei-v2-composer-row' },
          h('textarea', {
            value: draft,
            rows: 1,
            'aria-label': t('composer.label'),
            placeholder: sessionId === undefined ? t('composer.noSession') : t('composer.placeholder'),
            disabled: pending,
            onChange: (event) => {
              setDraft(event.target.value);
              if (notice !== null && notice.tone === 'error') setNotice(null);
            },
            onCompositionStart: () => {
              composingRef.current = true;
            },
            onCompositionEnd: () => {
              composingRef.current = false;
            },
            onKeyDown: (event) => {
              // Enter sends; Shift+Enter stays a newline; an in-flight IME
              // composition (Chinese input) never sends.
              const composing = composingRef.current || (event.nativeEvent !== undefined && event.nativeEvent.isComposing === true);
              if (event.key !== 'Enter' || event.shiftKey || composing) return;
              event.preventDefault();
              submit();
            },
          }),
          h('button', { type: 'submit', className: 'wei-v2-btn wei-v2-btn-primary', disabled: disabled }, pending ? t('composer.sending') : t('composer.send')),
        ),
        h(
          'div',
          { className: 'wei-v2-composer-meta' },
          h(
            'span',
            { className: 'wei-v2-composer-target' },
            sessionId === undefined ? t('composer.blocked') : t('composer.targetName', { name: targetTitle }),
          ),
          h('span', null, t('composer.hint')),
        ),
        notice !== null
          ? h(
              'p',
              {
                className: 'wei-v2-composer-notice',
                'data-tone': notice.tone,
                role: notice.tone === 'error' ? 'alert' : 'status',
              },
              notice.text,
            )
          : null,
      );
    }

    //#region drawer (shell.overlay) ---------------------------------------------
    /**
     * Self-drawn drawer over shell.overlay. The layer is click-through and each
     * entry opts back in: ".overlayLayer{pointer-events:none} .overlayLayer>*{
     * pointer-events:auto}" (dsh-client-ui-layout/lib/client.js:73, AppFrame CSS).
     * The shared Modal primitive is unavailable (only require('react')), so the
     * mask, Escape handling and Tab focus lock are minimal and local.
     */
    function WeiDrawer(props) {
      const t = makeT(props);
      const api = props.api;
      const open = React.useSyncExternalStore(api.drawer.subscribe, api.drawer.get);
      const data = useWeiProjection(resolveUseSessions(props), api, open);
      const surfaceRef = React.useRef(null);
      const restoreRef = React.useRef(null);
      const titleId = React.useId();

      React.useEffect(() => {
        if (!open) return undefined;
        restoreRef.current = typeof document !== 'undefined' ? document.activeElement : null;
        const surface = surfaceRef.current;
        if (surface !== null) surface.focus();
        const onKeyDown = (event) => {
          if (event.key === 'Escape') {
            event.preventDefault();
            api.drawer.close();
            return;
          }
          if (event.key !== 'Tab') return;
          const focusables = listFocusable(surface);
          if (focusables.length === 0) {
            event.preventDefault();
            return;
          }
          const first = focusables[0];
          const last = focusables[focusables.length - 1];
          const active = document.activeElement;
          const inside = surface !== null && active !== null && surface.contains(active);
          if (event.shiftKey && (active === first || !inside)) {
            event.preventDefault();
            last.focus();
          } else if (!event.shiftKey && (active === last || !inside)) {
            event.preventDefault();
            first.focus();
          }
        };
        document.addEventListener('keydown', onKeyDown, true);
        return () => {
          document.removeEventListener('keydown', onKeyDown, true);
          const restore = restoreRef.current;
          if (restore !== null && restore !== undefined && typeof restore.focus === 'function' && restore.isConnected) {
            try {
              restore.focus();
            } catch (error) {
              // the opener may have unmounted with its panel
            }
          }
        };
      }, [open, api]);

      if (!open) return null;

      const recent = normalizeRecent(data.view !== undefined ? data.view.recent : undefined);

      return h(
        'div',
        { className: 'wei-v2-drawer-layer', 'data-wei-drawer-layer': true },
        h('div', {
          className: 'wei-v2-drawer-mask',
          'aria-hidden': 'true',
          onClick: () => api.drawer.close(),
        }),
        h(
          'section',
          {
            ref: surfaceRef,
            className: 'wei-v2-drawer',
            role: 'dialog',
            'aria-modal': 'true',
            'aria-labelledby': titleId,
            tabIndex: -1,
            'data-wei-drawer': true,
            'data-wei-drawer-session': data.sessionId !== undefined ? String(data.sessionId) : '',
          },
          h(
            'header',
            { className: 'wei-v2-drawer-head' },
            h('h2', { className: 'wei-v2-drawer-title', id: titleId }, t('drawer.title')),
            h('button', { type: 'button', className: 'wei-v2-btn', onClick: () => api.drawer.close() }, t('drawer.close')),
          ),
          h(
            'div',
            { className: 'wei-v2-drawer-body' },
            recent.length === 0
              ? h(EmptyState, { title: t('drawer.empty') })
              : h(
                  'div',
                  { className: 'wei-v2-list', role: 'list' },
                  recent.map((entry) =>
                    h(
                      'article',
                      { key: entry.id, className: 'wei-v2-msg', role: 'listitem', 'data-wei-role': entry.role, 'data-wei-id': entry.id },
                      h('span', { className: 'wei-v2-msg-role' }, entry.role === 'user' ? t('role.user') : entry.role === 'assistant' ? t('role.assistant') : entry.role),
                      h('p', { className: 'wei-v2-msg-text' }, entry.text),
                    ),
                  ),
                ),
          ),
          h(
            'footer',
            { className: 'wei-v2-drawer-foot' },
            h('button', { type: 'button', className: 'wei-v2-btn', onClick: () => api.drawer.close() }, t('drawer.close')),
            h('button', { type: 'button', className: 'wei-v2-btn wei-v2-btn-primary', onClick: () => api.openConversation() }, t('drawer.back')),
          ),
        ),
      );
    }

    function listFocusable(root) {
      if (root === null || root === undefined) return [];
      const nodes = root.querySelectorAll('button, [href], input, select, textarea, [tabindex]:not([tabindex="-1"])');
      const out = [];
      for (const node of Array.from(nodes)) {
        if (node.disabled === true) continue;
        if (node.getAttribute('aria-hidden') === 'true') continue;
        out.push(node);
      }
      return out;
    }

    //#region sidebar icons ------------------------------------------------------
    /** ownerProps for sidebar.panellist occupants:
     *  SidebarPanelIconOwnerProps {size:number; active:boolean}
     *  (/tmp/dsh-slot-catalog.json), as PluginsPanelIcon consumes it at
     *  dsh-client-ui-plugin-manager/lib/client.js:4289-4291. Colors inherit
     *  currentColor so the sidebar owns selection styling. */
    const ICON_PATHS = {
      brief: ['M6 3h9l4 4v14H6z', 'M15 3v4h4', 'M9 11h7', 'M9 15h7', 'M9 19h4'],
      topic: ['M4 6h16', 'M4 12h10', 'M4 18h7', 'M18 15l3 3-3 3', 'M21 12v6'],
      task: ['M4 5h16v14H4z', 'M8 12l2.5 2.5L16 9'],
      output: ['M6 4h9l4 4v12H6z', 'M15 4v4h4', 'M10 14l4-4 4 4', 'M14 10v8'],
    };

    function makePanelIcon(kind) {
      const paths = ICON_PATHS[kind] !== undefined ? ICON_PATHS[kind] : ICON_PATHS.topic;
      function WeiPanelIcon(props) {
        const size = typeof props.size === 'number' && props.size > 0 ? props.size : 18;
        return h(
          'svg',
          {
            width: size,
            height: size,
            viewBox: '0 0 24 24',
            fill: 'none',
            stroke: 'currentColor',
            strokeWidth: 1.6,
            strokeLinecap: 'round',
            strokeLinejoin: 'round',
            'aria-hidden': 'true',
            focusable: 'false',
            'data-wei-icon': kind,
          },
          paths.map((path, index) => h('path', { key: 'p-' + index, d: path })),
        );
      }
      WeiPanelIcon.displayName = 'WeiPanelIcon(' + kind + ')';
      return WeiPanelIcon;
    }

    //#region plugin -------------------------------------------------------------
    /** Services this plugin needs. Names follow the shipped bundles: see
     *  dsh-client-ui-plan/lib/client.js:606-616 (slots, remote, remote.commands,
     *  remote.session, sessions, locale) and
     *  dsh-client-ui-plugin-manager/lib/client.js:4357-4367 (layout). */
    const inject = ['slots', 'locale', 'sessions', 'layout', 'remote', 'remote.commands', 'remote.session'];

    /**
     * Register 4 sidebar rows + 4 keyed main pages + one shell.bottom composer
     * + one shell.overlay drawer.
     * Shapes:
     * - sidebar.panellist: {name,id,order,label?,locale} (catalog registerOptions;
     *   dsh-client-ui-plugin-manager/lib/client.js:4484-4490,
     *   dsh-client-ui-schedule/lib/client.js:7484-7490).
     * - main (keyed): {name,key,locale} (dsh-client-ui-schedule/lib/client.js:7474-7481).
     * - shell.bottom (single): {name,locale} (dsh-experimental-inspector/lib/client.page.js:296-302).
     * - shell.overlay (list): {name,id,order,locale} (catalog registerOptions).
     * Every registration goes through ctx.slots.inject(slot, () => ctx.slots.register(...)),
     * which waits for the slot declaration and disposes with this fiber
     * (SERVICE_API slots.inject).
     */
    function apply(ctx) {
      ctx.effect(() => ctx.locale.register(NS, { zh: zh, en: en }), 'wei-v2-spike: dictionaries');
      ctx.effect(() => injectStyles(), 'wei-v2-spike: styles');

      const t = ctx.locale.bind(NS);
      const api = createApi(ctx);

      for (const panel of PANELS) {
        const Page = guarded(WeiPanelPage, panel.id + '.page');
        ctx.slots.inject('main', () =>
          ctx.slots.register(
            {
              name: 'main',
              key: panel.id,
              locale: NS,
              inject: () => ({ api: api, kind: panel.kind }),
            },
            Page,
          ),
        );

        const Icon = guarded(makePanelIcon(panel.kind), panel.id + '.icon');
        ctx.slots.inject('sidebar.panellist', () =>
          ctx.slots.register(
            {
              name: 'sidebar.panellist',
              id: panel.id,
              order: panel.order,
              label: () => t(panel.labelKey),
              locale: NS,
            },
            Icon,
          ),
        );
      }

      const Composer = guarded(WeiComposer, 'composer');
      ctx.slots.inject('shell.bottom', () =>
        ctx.slots.register(
          {
            name: 'shell.bottom',
            locale: NS,
            inject: () => ({ api: api }),
          },
          Composer,
        ),
      );

      const Drawer = guarded(WeiDrawer, 'drawer');
      ctx.slots.inject('shell.overlay', () =>
        ctx.slots.register(
          {
            name: 'shell.overlay',
            id: DRAWER_ID,
            order: 300,
            locale: NS,
            inject: () => ({ api: api }),
          },
          Drawer,
        ),
      );
    }

    return { inject: inject, apply: apply };
  },
});
