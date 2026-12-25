#!/usr/bin/env node
// Synchronise les README et docs de conventions du dépôt vers
// website/src/content/docs/. Les fichiers sources restent la seule source de
// vérité : ce script régénère intégralement les chemins générés à chaque
// exécution (voir "predev"/"prebuild"/"precheck").
//
// N'utilise que des modules natifs Node (aucune dépendance externe).

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const WEBSITE_ROOT = path.resolve(__dirname, '..');
const REPO_ROOT = path.resolve(WEBSITE_ROOT, '..');
const DOCS_OUT_DIR = path.join(WEBSITE_ROOT, 'src', 'content', 'docs');

const GITHUB_REPO_BLOB_BASE =
  'https://github.com/josephpage/kubernetes-workshops/blob/main';
const GITHUB_REPO_TREE_BASE =
  'https://github.com/josephpage/kubernetes-workshops/tree/main';

// ---------------------------------------------------------------------------
// Table de mapping : source (relative à la racine du dépôt) -> destination
// (relative à src/content/docs/), avec frontmatter optionnel. L'ordre de la
// table est celui de la navigation. `navLabel` remplace le libellé court
// déduit du titre.
// ---------------------------------------------------------------------------
const FILE_MAPPING = [
  {
    source: 'README.md',
    destination: 'introduction.md',
  },
  {
    source: 'demos/kratix/README.md',
    destination: 'ateliers/kratix.md',
    frontmatter: {
      description: 'Construire une plateforme self-service multi-cluster avec des Promises.',
    },
  },
  {
    source: 'demos/crossplane/README.md',
    destination: 'ateliers/crossplane.md',
    frontmatter: {
      description: 'Construire la même plateforme avec des Compositions, et comparer les deux approches.',
    },
  },
  {
    source: 'demos/kubeception/README.md',
    destination: 'ateliers/kubeception.md',
    frontmatter: { description: 'Déployer des clusters Kubernetes dans Kubernetes.' },
  },
  {
    source: 'demos/kong/README.md',
    destination: 'ateliers/kong.md',
    frontmatter: { description: 'Exposer des services avec une API Gateway et un Ingress Controller.' },
  },
  {
    source: 'demos/ax/README.md',
    destination: 'ateliers/ax.md',
    frontmatter: {
      description: 'Orchestrer des agents IA sandboxés avec google/ax et Agent Substrate.',
    },
  },
  {
    source: 'docs/workshop-template.md',
    destination: 'conventions/workshop-template.md',
  },
  {
    source: 'docs/workshop-quality-checklist.md',
    destination: 'conventions/workshop-quality-checklist.md',
  },
  {
    source: 'docs/agent-workflows.md',
    destination: 'conventions/agent-workflows.md',
  },
  {
    source: 'docs/repo-analysis.md',
    destination: 'conventions/repo-analysis.md',
  },
  {
    source: 'docs/kratix-vs-crossplane-comparison.md',
    destination: 'comparatifs/kratix-vs-crossplane-comparison.md',
  },
  {
    source: 'docs/platform-engineering-recommendations.md',
    destination: 'comparatifs/platform-engineering-recommendations.md',
  },
  {
    source: 'clusters/azure-managed/README.md',
    destination: 'environnements/azure-managed.md',
    navLabel: 'Azure',
  },
  {
    source: 'clusters/scaleway-kapsule/README.md',
    destination: 'environnements/scaleway-kapsule.md',
    navLabel: 'Scaleway Kapsule',
  },
];

// Chemins générés sous src/content/docs/ : seuls ceux-là sont supprimés au
// reset, pour préserver les fichiers écrits à la main (index.mdx).
const GENERATED_PATHS = [
  'introduction.md',
  'ateliers',
  'comparatifs',
  'conventions',
  'environnements',
];

// Index : chemin source (relatif à la racine du dépôt, normalisé en posix)
// -> entrée de mapping. Sert à résoudre les liens relatifs entre sources.
const sourceToMapping = new Map();
for (const entry of FILE_MAPPING) {
  sourceToMapping.set(toPosix(entry.source), entry);
}

function toPosix(p) {
  return p.split(path.sep).join('/');
}

function log(message) {
  console.log(`[sync-docs] ${message}`);
}

function fail(message) {
  console.error(`[sync-docs] ERREUR: ${message}`);
  process.exit(1);
}

// ---------------------------------------------------------------------------
// Étape a) Supprimer les chemins générés (et eux seuls).
// ---------------------------------------------------------------------------
function resetGeneratedContent() {
  for (const rel of GENERATED_PATHS) {
    fs.rmSync(path.join(DOCS_OUT_DIR, rel), { recursive: true, force: true });
  }
  fs.mkdirSync(DOCS_OUT_DIR, { recursive: true });
  log('contenu généré réinitialisé dans src/content/docs/.');
}

// ---------------------------------------------------------------------------
// Frontmatter YAML : parsing minimal + fusion + sérialisation.
// ---------------------------------------------------------------------------
const FRONTMATTER_RE = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?/;

function splitFrontmatter(content) {
  const match = content.match(FRONTMATTER_RE);
  if (!match) {
    return { frontmatter: {}, body: content };
  }
  const raw = match[1];
  const frontmatter = {};
  for (const line of raw.split(/\r?\n/)) {
    if (!line.trim()) continue;
    const idx = line.indexOf(':');
    if (idx === -1) continue;
    const key = line.slice(0, idx).trim();
    let value = line.slice(idx + 1).trim();
    // Retire les guillemets simples/doubles englobants.
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    frontmatter[key] = value;
  }
  return { frontmatter, body: content.slice(match[0].length) };
}

function serializeFrontmatterValue(value) {
  if (typeof value === 'number') return String(value);
  if (typeof value === 'boolean') return String(value);
  // Chaîne : toujours quotée (les titres contiennent ':' et des accents).
  // Objet : le JSON est du YAML valide.
  return JSON.stringify(value);
}

function buildFrontmatter(existing, additions) {
  const merged = { ...existing, ...additions };
  const lines = ['---'];
  for (const [key, value] of Object.entries(merged)) {
    lines.push(`${key}: ${serializeFrontmatterValue(value)}`);
  }
  lines.push('---', '');
  return lines.join('\n');
}

// ---------------------------------------------------------------------------
// Titre : Starlight exige un frontmatter "title" et l'affiche comme H1.
// On extrait donc le premier H1 de la source et on le retire du corps.
// ---------------------------------------------------------------------------
function extractTitle(body, sourceRelPath) {
  const match = body.match(/^#\s+(.+?)\s*$/m);
  if (!match) {
    fail(`pas de titre H1 dans "${sourceRelPath}" (requis par Starlight).`);
  }
  const title = match[1].trim();
  const idx = body.indexOf(match[0]);
  const stripped = (body.slice(0, idx) + body.slice(idx + match[0].length)).replace(/^\s*\n/, '');
  return { title, body: stripped };
}

// ---------------------------------------------------------------------------
// Réécriture des liens Markdown relatifs.
// ---------------------------------------------------------------------------
const MD_LINK_RE = /(!?\[[^\]]*\])\(([^)]+)\)/g;

function isIgnorableLink(target) {
  return (
    /^[a-z][a-z0-9+.-]*:/i.test(target) || // schéma (http:, https:, mailto:, etc.)
    target.startsWith('#') ||
    target.trim() === ''
  );
}

function splitTargetAndAnchor(target) {
  const hashIdx = target.indexOf('#');
  if (hashIdx === -1) return { path: target, anchor: '' };
  return { path: target.slice(0, hashIdx), anchor: target.slice(hashIdx) };
}

function rewriteLinksInContent(content, sourceRelPath) {
  const sourceDirAbs = path.dirname(path.join(REPO_ROOT, sourceRelPath));

  return content.replace(MD_LINK_RE, (full, labelPart, rawTarget) => {
    const target = rawTarget.trim();
    if (isIgnorableLink(target)) {
      return full;
    }

    const { path: targetPathPart, anchor } = splitTargetAndAnchor(target);
    if (targetPathPart === '') {
      // Lien de type "#ancre" déjà filtré, mais on protège quand même.
      return full;
    }

    // Résout le chemin absolu (sur disque) de la cible.
    const targetAbs = path.resolve(sourceDirAbs, targetPathPart);
    const targetRelToRepo = toPosix(path.relative(REPO_ROOT, targetAbs));

    const targetMapping = sourceToMapping.get(targetRelToRepo);

    if (targetMapping) {
      // La cible est un fichier source synchronisé : on pointe vers la route
      // du site (Astro ne réécrit pas les liens .md relatifs).
      const route = '/' + targetMapping.destination.replace(/\.md$/, '') + '/';
      return `${labelPart}(${route}${anchor})`;
    }

    // Sinon : lien vers un fichier/dossier hors périmètre synchronisé -> GitHub.
    let existsAsDir = false;
    try {
      existsAsDir = fs.statSync(targetAbs).isDirectory();
    } catch {
      existsAsDir = false;
    }
    const base = existsAsDir ? GITHUB_REPO_TREE_BASE : GITHUB_REPO_BLOB_BASE;
    const githubUrl = `${base}/${targetRelToRepo}${anchor}`;
    return `${labelPart}(${githubUrl})`;
  });
}

// ---------------------------------------------------------------------------
// Libellé court pour la navigation : « Atelier Kratix : Construire… » ->
// « Kratix », « Kratix vs Crossplane — Quel socle… » -> « Kratix vs Crossplane ».
// ---------------------------------------------------------------------------
function splitTitle(title) {
  const [head, ...rest] = title.split(/\s+[:—]\s+/);
  return { label: head.replace(/^Atelier\s+/, ''), subtitle: rest.join(' : ') };
}

// ---------------------------------------------------------------------------
// Fiche d'un atelier, lue dans son README : section « Résumé » (niveau, durée,
// public, environnement), étapes du déroulé et statut de rédaction.
// ---------------------------------------------------------------------------
const FACT_KEYS = {
  niveau: 'niveau',
  'durée cible': 'duree',
  public: 'public',
  'environnement cible': 'environnement',
};
const FACT_RE = /^[-*]\s+\*\*([^*]+)\*\*\s*:\s*(.+)$/;
const STATUT_RE = /^> \*\*Statut\s*:\s*([^*]+?)\.?\*\*\s*(.*)$/m;

function plainText(markdown) {
  const text = markdown
    .replace(/\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\*\*|`/g, '')
    .trim()
    .replace(/\.$/, '');
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function extractAtelier(body, title) {
  const { label, subtitle } = splitTitle(title);
  const atelier = { label, etapes: 0 };
  if (subtitle) atelier.sousTitre = plainText(subtitle);

  // Mêmes jalons que scripts/remark-atelier.mjs, hors blocs de code.
  const withoutCode = body.replace(/^\s*```[\s\S]*?^\s*```/gm, '');
  atelier.etapes = (withoutCode.match(/^### (Étape|Exercice) \d+\s*:/gm) ?? []).length;

  const statut = body.match(STATUT_RE);
  if (statut) atelier.statut = statut[1].trim();

  const resume = body.match(/^## Résumé\s*\n([\s\S]*?)(?=^## )/m);
  if (!resume) return { atelier, body };

  let onlyFacts = true;
  for (const line of resume[1].split('\n')) {
    if (!line.trim() || line.trim() === '---') continue;
    const fact = line.match(FACT_RE);
    const key = fact && FACT_KEYS[fact[1].trim().toLowerCase()];
    if (key) atelier[key] = plainText(fact[2]);
    else onlyFacts = false;
  }
  // La fiche est affichée en tête de page : on ne la répète pas dans le corps,
  // sauf si la section contient autre chose.
  return { atelier, body: onlyFacts ? body.replace(resume[0], '') : body };
}

// ---------------------------------------------------------------------------
// Encadrés : alertes GitHub (« > [!WARNING] ») et statut -> asides Starlight.
// ---------------------------------------------------------------------------
const ALERTS = { NOTE: 'note', TIP: 'tip', IMPORTANT: 'note', WARNING: 'caution', CAUTION: 'danger' };

function convertAlerts(body) {
  return body
    .replace(STATUT_RE, (_, statut, text) => `:::caution[Guide ${statut === 'brouillon' ? 'à l’état de brouillon' : statut}]\n${text}\n:::`)
    .replace(
      /^> \[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*\n((?:^>.*(?:\n|$))+)/gm,
      (_, type, quoted) => `:::${ALERTS[type]}\n${quoted.replace(/^> ?/gm, '').trimEnd()}\n:::\n`,
    );
}

// ---------------------------------------------------------------------------
// Copie + frontmatter + réécriture des liens.
// ---------------------------------------------------------------------------
function syncFile(entry, index) {
  const sourceAbs = path.join(REPO_ROOT, entry.source);
  if (!fs.existsSync(sourceAbs)) {
    fail(
      `fichier source manquant: "${entry.source}" (attendu pour générer "${entry.destination}").`,
    );
  }

  const rawContent = fs.readFileSync(sourceAbs, 'utf8');
  const { frontmatter: existingFrontmatter, body } = splitFrontmatter(rawContent);

  const { title, body: bodyWithoutH1 } = extractTitle(body, entry.source);
  const isAtelier = entry.destination.startsWith('ateliers/');
  const { atelier, body: content } = isAtelier
    ? extractAtelier(bodyWithoutH1, title)
    : { atelier: undefined, body: bodyWithoutH1 };

  const additions = {
    title,
    sidebar: {
      label: entry.navLabel ?? splitTitle(title).label,
      // Les guides en cours de rédaction passent après les ateliers complets.
      order: index + (atelier?.statut ? 1000 : 0),
      ...(atelier?.statut ? { badge: { text: 'Brouillon', variant: 'caution' } } : {}),
    },
    ...(atelier ? { atelier } : {}),
    editUrl: `${GITHUB_REPO_BLOB_BASE}/${toPosix(entry.source)}`,
    ...(entry.frontmatter ?? {}),
  };

  const frontmatterBlock = buildFrontmatter(existingFrontmatter, additions);
  const rewrittenBody = rewriteLinksInContent(convertAlerts(content), entry.source);

  const finalContent = `${frontmatterBlock}\n${rewrittenBody}`;

  const destAbs = path.join(DOCS_OUT_DIR, entry.destination);
  fs.mkdirSync(path.dirname(destAbs), { recursive: true });
  fs.writeFileSync(destAbs, finalContent, 'utf8');
}

function run() {
  resetGeneratedContent();

  let count = 0;
  for (const entry of FILE_MAPPING) {
    syncFile(entry, count);
    count += 1;
  }

  log(`${count} fichier(s) synchronisé(s) vers "${path.relative(REPO_ROOT, DOCS_OUT_DIR)}".`);
}

run();
