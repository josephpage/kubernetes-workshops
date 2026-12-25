// Rend les diagrammes Mermaid côté client et suit le thème clair/sombre.
// Chargé sur chaque page via injectScript (astro.config.mjs) ; le paquet
// mermaid n'est téléchargé (chunk séparé) que si la page contient un
// diagramme, grâce à l'import dynamique.
const blocks = document.querySelectorAll('pre.mermaid');

const PALETTES = {
  light: {
    primaryColor: '#ffffff',
    primaryBorderColor: '#0e2356',
    primaryTextColor: '#0e2356',
    lineColor: '#00728a',
    clusterBkg: '#e3f3f6',
    clusterBorder: '#a9d6de',
    titleColor: '#0e2356',
    edgeLabelBackground: '#f4f6fa',
  },
  dark: {
    primaryColor: '#1b2b57',
    primaryBorderColor: '#6f8bd0',
    primaryTextColor: '#ffffff',
    lineColor: '#2cc6d6',
    clusterBkg: '#0f2a40',
    clusterBorder: '#23566a',
    titleColor: '#ffffff',
    edgeLabelBackground: '#111b36',
  },
};

if (blocks.length > 0) {
  const { default: mermaid } = await import('mermaid');

  const sources = new Map();
  blocks.forEach((el) => sources.set(el, el.textContent));

  async function render() {
    const mode = document.documentElement.dataset.theme === 'light' ? 'light' : 'dark';
    for (const [el, code] of sources) {
      el.removeAttribute('data-processed');
      el.textContent = code;
    }
    mermaid.initialize({
      startOnLoad: false,
      theme: 'base',
      themeVariables: { ...PALETTES[mode], darkMode: mode === 'dark', fontSize: '16px' },
      flowchart: { nodeSpacing: 24, rankSpacing: 48 },
    });
    await mermaid.run({ nodes: [...sources.keys()] });
  }

  // Les diagrammes d'architecture sont plus larges que la colonne de texte :
  // chacun peut s'ouvrir en grand, ajusté à la fenêtre tant qu'il reste lisible.
  const dialog = document.createElement('dialog');
  dialog.className = 'diagramme-plein not-content';
  dialog.setAttribute('aria-label', 'Diagramme agrandi');
  dialog.innerHTML =
    '<form method="dialog"><button class="diagramme-bouton">Fermer</button></form><div class="diagramme-vue" tabindex="0"></div>';
  document.body.append(dialog);
  const view = dialog.querySelector('.diagramme-vue');
  dialog.addEventListener('click', (event) => {
    if (event.target === dialog) dialog.close();
  });
  dialog.addEventListener('close', () => view.replaceChildren());

  for (const el of blocks) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'diagramme-bouton';
    button.textContent = 'Agrandir le diagramme';
    button.addEventListener('click', () => {
      const svg = el.querySelector('svg')?.cloneNode(true);
      if (!svg) return;
      svg.style.maxWidth = 'none';
      view.replaceChildren(svg);
      dialog.showModal();
      const { width } = svg.viewBox.baseVal;
      const scale = Math.min(1, Math.max(0.65, view.clientWidth / width));
      svg.style.width = `${Math.floor(width * scale)}px`;
    });
    el.after(button);
  }

  render();
  new MutationObserver(render).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ['data-theme'],
  });
}
