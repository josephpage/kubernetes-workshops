// Repère la structure pédagogique des ateliers pour pouvoir la mettre en forme :
// - « ### Étape 1 : … » / « ### Exercice 1 : … » deviennent des jalons
//   (data-etape), suivis par src/scripts/progression.js ;
// - les sections communes à tous les ateliers reçoivent un data-section.
// Le texte des titres est inchangé : ancres et sommaire restent identiques.
const JALON_RE = /^((?:Étape|Exercice) \d+)(\s*:\s*)/;
const SECTIONS = [
  [/^Objectifs/, 'objectifs'],
  [/^Validation/, 'validation'],
  [/^Questions de débrief/, 'debrief'],
  [/^Nettoyage/, 'nettoyage'],
];

function span(className, value) {
  return {
    type: 'emphasis',
    data: { hName: 'span', hProperties: { className: [className] } },
    children: [{ type: 'text', value }],
  };
}

export function remarkAtelier() {
  return (tree, file) => {
    if (!/[\\/]docs[\\/]ateliers[\\/]/.test(file.path ?? '')) return;
    for (const node of tree.children) {
      const first = node.children?.[0];
      if (node.type !== 'heading' || first?.type !== 'text') continue;

      if (node.depth === 2) {
        const section = SECTIONS.find(([re]) => re.test(first.value));
        if (section) node.data = { ...node.data, hProperties: { 'data-section': section[1] } };
      }

      const jalon = node.depth === 3 && first.value.match(JALON_RE);
      if (jalon) {
        node.data = { ...node.data, hProperties: { 'data-etape': '' } };
        node.children.splice(
          0,
          1,
          span('etape-numero', jalon[1]),
          span('etape-sep', jalon[2]),
          { type: 'text', value: first.value.slice(jalon[0].length) },
        );
      }
    }
  };
}
