import { start, dispatch_event } from '../_build/js/debug/build/web/web.js';

// id → DOM node mirror. This file is the framework's visual debugger:
// it applies the real op protocol, so what you see is what the
// reconciler actually emits — including its mistakes.
const mirror = new Map();
const ROOT = 0;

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
  switch (spec.kind) {
    case 'column': el = document.createElement('div'); el.style.display = 'flex'; el.style.flexDirection = 'column'; break;
    case 'row': el = document.createElement('div'); el.style.display = 'flex'; el.style.flexDirection = 'row'; break;
    case 'scroll': el = document.createElement('div'); el.style.overflowY = 'auto'; el.style.flex = '1'; el.style.minHeight = '0'; break;
    case 'text': el = document.createElement('div'); break;
    case 'button': el = document.createElement('button'); break;
    case 'text-input': el = document.createElement('input'); el.type = 'text'; break;
    case 'image': el = document.createElement('img'); break;
    case 'spacer': el = document.createElement('div'); break;
    default: el = document.createElement('div'); el.dataset.custom = spec.kind;
  }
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
  const batch = JSON.parse(batchJson);
  batch.ops.forEach(applyOp);
  // keep the scroll container pinned to the bottom like a chat app
  document.querySelectorAll('[data-key="messages"]').forEach(s => { s.scrollTop = s.scrollHeight; });
}

flush(start());
