import { initial_state, reduce, view } from '../_build/js/release/build/ui/ui.js';

const app = document.getElementById('app');
let state = initial_state();

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function inputAction(id) {
  return `set-${id}`;
}

function renderNode(spec) {
  switch (spec.kind) {
    case 'column':
    case 'row': {
      const node = el('div', `ui-${spec.kind}`);
      spec.children.forEach(child => node.appendChild(renderNode(child)));
      return node;
    }
    case 'panel': {
      const node = el('section', 'ui-panel');
      node.appendChild(el('h2', 'ui-panel-title', spec.text));
      spec.children.forEach(child => node.appendChild(renderNode(child)));
      return node;
    }
    case 'label':
      return el('div', 'ui-label', spec.text);
    case 'button': {
      const node = el('button', spec.look === 'blender' ? 'look-blender' : '', spec.text);
      node.type = 'button';
      node.dataset.action = spec.id;
      return node;
    }
    case 'checkbox': {
      const label = el('label', 'ui-checkbox');
      const input = document.createElement('input');
      input.type = 'checkbox';
      input.checked = spec.checked;
      input.dataset.inputAction = inputAction(spec.id);
      if (spec.look === 'blender') input.className = 'look-blender';
      label.append(input, document.createTextNode(spec.text));
      return label;
    }
    case 'number-slider': {
      const wrap = el('label', 'ui-field');
      wrap.appendChild(el('span', '', spec.text));
      const input = document.createElement('input');
      input.type = 'range';
      input.min = spec.min;
      input.max = spec.max;
      input.step = spec.step;
      input.value = spec.value;
      input.dataset.inputAction = inputAction(spec.id);
      if (spec.look === 'blender') input.className = 'look-blender';
      const output = el('output', '', Number(spec.value).toFixed(2));
      output.htmlFor = spec.id;
      wrap.append(input, output);
      return wrap;
    }
    case 'dropdown': {
      const select = document.createElement('select');
      spec.items.forEach((item, index) => {
        const option = document.createElement('option');
        option.value = item;
        option.textContent = item;
        option.selected = index === Math.round(spec.value);
        select.appendChild(option);
      });
      select.dataset.inputAction = inputAction(spec.id);
      if (spec.look === 'blender') select.className = 'look-blender';
      return select;
    }
    case 'progress-bar': {
      const progress = document.createElement('progress');
      progress.max = 1;
      progress.value = spec.value;
      if (spec.look === 'blender') progress.className = 'look-blender';
      return progress;
    }
    case 'custom': {
      const node = el('div', 'ui-custom', spec.text);
      node.dataset.customKind = spec.id;
      return node;
    }
    default:
      return el('pre', '', `Unknown node: ${spec.kind}`);
  }
}

function render() {
  const spec = JSON.parse(view(state));
  app.replaceChildren(renderNode(spec));
}

app.addEventListener('click', event => {
  const button = event.target.closest('[data-action]');
  if (!button) return;
  state = reduce(state, button.dataset.action, 0, '');
  render();
});

app.addEventListener('change', event => {
  const input = event.target.closest('[data-input-action]');
  if (!input) return;
  const numeric = input.type === 'range' ? Number(input.value) : 0;
  const string = input.tagName === 'SELECT' ? input.value : '';
  state = reduce(state, input.dataset.inputAction, numeric, string);
  render();
});

render();
