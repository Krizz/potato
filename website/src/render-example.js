function element(tag, className, text) {
  const node = document.createElement(tag);
  node.className = className;
  if (text) node.textContent = text;
  return node;
}

function button(label, action, className = 'card-action') {
  const node = element('button', className, label);
  node.type = 'button';
  node.addEventListener('click', action);
  return node;
}

function heading(title, subtitle) {
  const head = element('div', 'card-heading');
  head.append(element('h2', '', title));
  if (subtitle) head.append(element('small', '', subtitle));
  return head;
}

function row(item, index, layout) {
  const line = element('div', 'card-line');
  line.append(element('span', '', item.label));
  if (item.value) line.append(element('strong', '', item.value));
  if (layout === 'steps') {
    const step = element('label', 'card-row step');
    const check = element('input', '');
    check.type = 'checkbox';
    step.append(check, element('span', 'step-number', String(index + 1)), line);
    return step;
  }
  const entry = element('div', 'card-row');
  entry.append(line);
  if (item.detail) entry.append(element('small', '', item.detail));
  if (item.url) {
    const link = element('a', 'card-source', new URL(item.url).hostname.replace(/^www\./, ''));
    link.href = item.url;
    link.target = '_blank';
    link.rel = 'noopener noreferrer';
    entry.append(link);
  }
  return entry;
}

function menu(root, example) {
  const grid = element('div', 'menu-items');
  example.items.forEach((item, index) => {
    const choice = button(item.label, () => {
      const back = button('Back to menu', () => {
        renderExample(root, example);
        root.querySelectorAll('.menu-items button')[index].focus({ preventScroll: true });
      });
      root.replaceChildren(heading(item.label, item.value), element('p', 'dish', item.detail), back);
      back.focus({ preventScroll: true });
    }, 'dish-option');
    choice.append(element('small', '', item.value));
    grid.append(choice);
  });
  return grid;
}

function boardingPass(example) {
  const ticket = element('div', 'boarding-pass');
  const route = element('strong', '', example.text);
  const seat = element('strong', '', example.seat);
  ticket.append(route, seat, element('span', '', example.detail), element('span', '', example.position));
  const zoom = button('Enlarge', () => {
    const large = ticket.classList.toggle('large');
    zoom.textContent = large ? 'Show smaller' : 'Enlarge';
    zoom.setAttribute('aria-expanded', String(large));
  });
  zoom.setAttribute('aria-expanded', 'false');
  return [ticket, zoom];
}

export function renderExample(root, example) {
  const { layout, title, subtitle, items, text, detail, copy, choices } = example;
  root.dataset.layout = layout;
  root.replaceChildren(heading(title, subtitle));
  root.scrollTop = 0;
  if (layout === 'menu') {
    root.append(menu(root, example));
  } else if (layout === 'media') {
    root.append(...boardingPass(example));
  } else if (items) {
    const list = element('div', 'card-list');
    const rows = items.map((item, index) => row(item, index, layout));
    list.append(...rows);
    root.append(list);
    if (items.length <= 3 || layout === 'steps') return;
    const toggle = button('', () => expand(toggle.getAttribute('aria-expanded') !== 'true'));
    function expand(expanded) {
      rows.slice(3).forEach(item => { item.hidden = !expanded; });
      toggle.textContent = expanded ? 'Show less' : 'Show ' + (items.length - 3) + ' more';
      toggle.setAttribute('aria-expanded', String(expanded));
      if (!expanded) root.scrollTop = 0;
    }
    expand(false);
    root.append(toggle);
  } else {
    const code = layout === 'code';
    const value = element(code ? 'pre' : 'p', text.length > 40 ? 'long-answer' : 'short-answer', text);
    root.append(value);
    if (detail) root.append(element('small', 'card-detail', detail));
    if (choices) {
      const actions = element('div', 'menu-items');
      for (const choice of choices) {
        actions.append(button(choice, () => {
          root.replaceChildren(heading(choice === 'Cancel' ? 'Cancelled' : 'Demo complete'),
            element('p', '', 'No message was sent.'));
        }));
      }
      root.append(actions);
    }
    if (!copy) return;
    const copyButton = button('Copy', async () => {
      try {
        await navigator.clipboard.writeText(text);
        copyButton.textContent = 'Copied ✓';
      } catch {
        window.getSelection().selectAllChildren(value);
        copyButton.textContent = 'Selected for copying';
      }
    });
    root.append(copyButton);
  }
}
