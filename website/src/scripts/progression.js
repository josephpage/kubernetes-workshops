// Progression dans les ateliers, conservée dans le navigateur (localStorage) :
// un bouton « terminée » à la fin de chaque étape, reflété dans l'en-tête de
// l'atelier, le sommaire et les cartes de l'accueil.
const KEY = 'kw:progression';

function load() {
  try {
    return JSON.parse(localStorage.getItem(KEY)) ?? {};
  } catch {
    return {};
  }
}

function save(state) {
  try {
    localStorage.setItem(KEY, JSON.stringify(state));
  } catch {
    // Stockage indisponible (navigation privée) : la progression vaut pour la page.
  }
}

const state = load();

function fill(el, flags) {
  const done = flags.filter(Boolean).length;
  el.querySelectorAll('.jalons i').forEach((seg, i) => seg.classList.toggle('fait', Boolean(flags[i])));
  const text = el.querySelector('[data-progression-texte]');
  text.dataset.initial ??= text.textContent;
  if (done === 0) text.textContent = text.dataset.initial;
  else if (done === flags.length) text.textContent = 'Atelier terminé';
  else text.textContent = `${done} sur ${flags.length} étapes terminées`;
}

// Cartes de l'accueil.
for (const card of document.querySelectorAll('[data-atelier]')) {
  const total = card.querySelectorAll('.jalons i').length;
  const done = Math.min(state[card.dataset.atelier]?.length ?? 0, total);
  if (total) fill(card, Array.from({ length: total }, (_, i) => i < done));
}

// Page d'atelier.
const header = document.querySelector('[data-atelier-page]');
const steps = [...document.querySelectorAll('h3[data-etape]')];

if (header && steps.length) {
  const id = header.dataset.atelierPage;
  const ids = new Set(steps.map((h) => h.id));
  // Oublie les étapes renommées ou supprimées depuis la dernière visite.
  let done = new Set((state[id] ?? []).filter((step) => ids.has(step)));
  const resume = header.querySelector('[data-reprendre]');
  const reset = header.querySelector('[data-reinitialiser]');
  const buttons = new Map();

  function render() {
    fill(header, steps.map((h) => done.has(h.id)));
    for (const h of steps) {
      const isDone = done.has(h.id);
      const name = h.querySelector('.etape-numero').textContent;
      h.classList.toggle('fait', isDone);
      const button = buttons.get(h.id);
      button.setAttribute('aria-pressed', String(isDone));
      button.textContent = isDone ? `${name} terminée` : `Marquer comme terminée`;
      button.setAttribute('aria-label', `${name} terminée`);
      document
        .querySelectorAll(`starlight-toc a[href="#${CSS.escape(h.id)}"], mobile-starlight-toc a[href="#${CSS.escape(h.id)}"]`)
        .forEach((a) => a.classList.toggle('fait', isDone));
    }
    const next = steps.find((h) => !done.has(h.id));
    resume.hidden = !next;
    if (next) {
      resume.href = `#${next.id}`;
      resume.textContent = done.size
        ? `Reprendre : ${next.querySelector('.etape-numero').textContent.toLowerCase()}`
        : 'Aller à la première étape';
    }
    reset.hidden = done.size === 0;
  }

  function commit() {
    state[id] = [...done];
    save(state);
    render();
  }

  for (const h of steps) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'etape-bouton not-content';
    button.addEventListener('click', () => {
      if (!done.delete(h.id)) done.add(h.id);
      commit();
    });
    buttons.set(h.id, button);

    // Fin de l'étape : juste avant le prochain titre de niveau 2 ou 3.
    let last = h.closest('.sl-heading-wrapper') ?? h;
    while (last.nextElementSibling && !last.nextElementSibling.matches('.level-h2, .level-h3, h2, h3, hr, footer')) {
      last = last.nextElementSibling;
    }
    last.after(button);
  }

  reset.addEventListener('click', () => {
    done = new Set();
    commit();
  });
  render();
}
