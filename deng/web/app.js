import { start, dispatch_event } from '../../_build/js/release/build/wei/deng/web/web.js';

// id → DOM node mirror. This file is the framework's visual debugger:
// it applies the real op protocol, so what you see is what the
// reconciler actually emits — including its mistakes.
const mirror = new Map();
const ROOT = 0;
const opStats = {
  batches: 0,
  ops: 0,
  parseMs: 0,
  applyMs: 0,
  flushMs: 0,
  maxFlushMs: 0,
};

function hex(n) {
  return '#' + (n & 0xffffff).toString(16).padStart(6, '0');
}

function applySize(el, dim, size) {
  const prop = dim === 'width' ? 'width' : 'height';
  if (size.type === 'px') el.style[prop] = size.value + 'px';
  else if (size.type === 'fill') { el.style[prop] = '100%'; el.style.flex = '1'; }
}

function applyProps(el, props) {
  // reset debug-relevant inline styles, then reapply — coarse like the protocol
  el.style.cssText = el.dataset.baseStyle || '';
  for (const p of props) {
    switch (p.type) {
      case 'width': applySize(el, 'width', p.size); break;
      case 'height': applySize(el, 'height', p.size); break;
      case 'gap': el.style.gap = p.value + 'px'; break;
      case 'padding': el.style.padding = p.value + 'px'; break;
      case 'font-size': el.style.fontSize = p.value + 'px'; break;
      case 'bold': el.style.fontWeight = p.value ? '600' : '400'; break;
      case 'color': el.style.color = hex(p.value); break;
      case 'background': el.style.background = hex(p.value); break;
      case 'corner-radius': el.style.borderRadius = p.value + 'px'; break;
      case 'placeholder': if (el.tagName === 'INPUT') el.placeholder = p.value; break;
      case 'value': if (el.tagName === 'INPUT') el.value = p.value; break;
    }
  }
}

function wireEvents(el, on) {
  for (const [event, handlerId] of on) {
    if (event === 'click') {
      el.addEventListener('click', () => flush(dispatch_event(handlerId, '')));
    } else if (event === 'input') {
      el.addEventListener('input', () => flush(dispatch_event(handlerId, el.value)));
    } else if (event === 'submit') {
      el.addEventListener('keydown', e => {
        if (e.key === 'Enter') flush(dispatch_event(handlerId, ''));
      });
    }
  }
}

function createNode(spec) {
  let el;
  let baseStyle = '';
  switch (spec.kind) {
    case 'column': el = document.createElement('div'); baseStyle = 'display:flex;flex-direction:column;'; break;
    case 'row': el = document.createElement('div'); baseStyle = 'display:flex;flex-direction:row;'; break;
    case 'scroll': el = document.createElement('div'); baseStyle = 'overflow-y:auto;flex:1;min-height:0;'; break;
    case 'text': el = document.createElement('div'); break;
    case 'button': el = document.createElement('button'); break;
    case 'text-input': el = document.createElement('input'); el.type = 'text'; break;
    case 'image': el = document.createElement('img'); break;
    case 'spacer': el = document.createElement('div'); break;
    default: el = document.createElement('div'); el.dataset.custom = spec.kind;
  }
  el.dataset.baseStyle = baseStyle;
  el.dataset.dengId = spec.id;
  if (spec.key) el.dataset.key = spec.key;
  applyProps(el, spec.props);
  if (spec.kind === 'text' || spec.kind === 'button') el.textContent = spec.text;
  if (spec.kind === 'text-input') el.value = spec.text;
  el.dataset.mirrorId = String(spec.id);
  wireEvents(el, spec.on);
  return el;
}

function applyOp(op) {
  if (op.op === 'create') {
    const el = createNode(op);
    mirror.set(op.id, el);
    const parent = op.parent === ROOT ? document.getElementById('app') : mirror.get(op.parent);
    if (!parent) return;
    const ref = parent.children[op.index] || null;
    parent.insertBefore(el, ref);
  } else if (op.op === 'update') {
    const el = mirror.get(op.id);
    if (!el) return;
    applyProps(el, op.props);
    if (el.tagName === 'INPUT') {
      if (el.value !== op.text) el.value = op.text;
    } else if (el.childElementCount === 0) {
      el.textContent = op.text;
    }
  } else if (op.op === 'remove') {
    const el = mirror.get(op.id);
    if (el) {
      el.querySelectorAll('[data-mirror-id]').forEach(child => mirror.delete(Number(child.dataset.mirrorId)));
      el.remove();
      mirror.delete(op.id);
    }
  } else if (op.op === 'move') {
    const el = mirror.get(op.id);
    const parent = op.parent === ROOT ? document.getElementById('app') : mirror.get(op.parent);
    if (!el || !parent) return;
    const ref = parent.children[op.index] || null;
    parent.insertBefore(el, ref);
  }
}

function flush(batchJson) {
  const t0 = performance.now();
  const batch = JSON.parse(batchJson);
  const t1 = performance.now();
  batch.ops.forEach(applyOp);
  const t2 = performance.now();
  // keep the scroll container pinned to the bottom like a chat app
  document.querySelectorAll('[data-key="messages"]').forEach(s => { s.scrollTop = s.scrollHeight; });
  const t3 = performance.now();
  opStats.batches += 1;
  opStats.ops += batch.ops.length;
  opStats.parseMs += t1 - t0;
  opStats.applyMs += t2 - t1;
  opStats.flushMs += t3 - t0;
  opStats.maxFlushMs = Math.max(opStats.maxFlushMs, t3 - t0);
  return batch.ops.length;
}

function percentile(values, p) {
  if (values.length === 0) return 0;
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.min(sorted.length - 1, Math.floor((p / 100) * sorted.length))];
}

function summarizeMs(values) {
  const total = values.reduce((a, b) => a + b, 0);
  return {
    count: values.length,
    meanMs: total / Math.max(1, values.length),
    p50Ms: percentile(values, 50),
    p95Ms: percentile(values, 95),
    maxMs: Math.max(0, ...values),
  };
}

function summarizeFrames(values) {
  const total = values.reduce((a, b) => a + b, 0);
  return {
    count: values.length,
    fps: values.length / (total / 1000),
    meanMs: total / Math.max(1, values.length),
    p50Ms: percentile(values, 50),
    p95Ms: percentile(values, 95),
    maxMs: Math.max(0, ...values),
    over20ms: values.filter(v => v > 20).length,
  };
}

function round(value) {
  return Math.round(value * 1000) / 1000;
}

function roundMetric(value) {
  if (typeof value === 'number') return round(value);
  if (Array.isArray(value)) return value.map(roundMetric);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, roundMetric(v)]));
  }
  return value;
}

function nextFrame() {
  return new Promise(resolve => requestAnimationFrame(resolve));
}

function benchEnabled() {
  return location.hash.includes('bench') || new URLSearchParams(location.search).has('bench');
}

async function measureScroll(scroller, frameCount = 180) {
  scroller.scrollTop = 0;
  await nextFrame();
  await nextFrame();
  const deltas = [];
  let previous = 0;
  await new Promise(resolve => {
    function step(now) {
      if (previous) deltas.push(now - previous);
      previous = now;
      scroller.scrollTop += 24;
      if (deltas.length < frameCount) requestAnimationFrame(step);
      else resolve();
    }
    requestAnimationFrame(step);
  });
  return deltas;
}

function publishBenchResult(result) {
  const rounded = roundMetric(result);
  window.__dengPerfResult = rounded;
  const json = JSON.stringify(rounded);
  console.log('DENG_PERF ' + json);
  if (window.DengPerf && typeof window.DengPerf.report === 'function') {
    window.DengPerf.report(json);
  }
  const pre = document.createElement('pre');
  pre.id = 'deng-perf';
  pre.textContent = json;
  pre.style.cssText = 'position:fixed;right:8px;bottom:8px;z-index:10;max-width:48vw;max-height:32vh;overflow:auto;margin:0;padding:8px;background:rgba(0,0,0,.78);color:#8f8;font:10px/1.3 monospace;white-space:pre-wrap;';
  document.body.appendChild(pre);
}

async function runBench() {
  await nextFrame();
  await nextFrame();
  const composer = document.querySelector('[data-key="composer"]');
  const scroller = document.querySelector('[data-key="messages"]');
  if (!composer || !scroller) throw new Error('benchmark composer/messages node missing');

  const inputTimes = [];
  const submitTimes = [];
  const messageCount = 120;
  for (let i = 0; i < messageCount; i++) {
    composer.value = `bench message ${i}`;
    let t0 = performance.now();
    composer.dispatchEvent(new Event('input', { bubbles: true }));
    inputTimes.push(performance.now() - t0);
    t0 = performance.now();
    composer.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    submitTimes.push(performance.now() - t0);
    if (i % 20 === 19) await nextFrame();
  }

  const scrollDeltas = await measureScroll(scroller);
  const scrollGeometry = {
    scrollHeight: scroller.scrollHeight,
    clientHeight: scroller.clientHeight,
    endScrollTop: scroller.scrollTop,
    maxScrollTop: scroller.scrollHeight - scroller.clientHeight,
  };
  publishBenchResult({
    kind: 'deng-web-dom-probe',
    userAgent: navigator.userAgent,
    viewport: { width: innerWidth, height: innerHeight },
    initial: window.__dengInitialPerf,
    messages: messageCount + 2,
    mirrorNodes: mirror.size,
    input: summarizeMs(inputTimes),
    submit: summarizeMs(submitTimes),
    eventRoundTrip: summarizeMs(inputTimes.map((v, i) => v + submitTimes[i])),
    scroll: summarizeFrames(scrollDeltas),
    scrollGeometry,
    domOps: {
      ...opStats,
      meanFlushMs: opStats.flushMs / Math.max(1, opStats.batches),
    },
  });
}

const initialT0 = performance.now();
const initialOps = flush(start());
window.__dengInitialPerf = {
  ms: performance.now() - initialT0,
  ops: initialOps,
  nodes: mirror.size,
};

if (benchEnabled()) {
  runBench().catch(error => {
    const result = { kind: 'deng-web-dom-probe', error: String(error && error.stack || error) };
    publishBenchResult(result);
  });
}
