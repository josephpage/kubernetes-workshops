import { defineCollection } from 'astro:content';
import { z } from 'astro/zod';
import { docsLoader } from '@astrojs/starlight/loaders';
import { docsSchema } from '@astrojs/starlight/schema';

// Fiche d'un atelier, extraite de son README par scripts/sync-docs.mjs.
const atelier = z.object({
  label: z.string(),
  sousTitre: z.string().optional(),
  etapes: z.number(),
  niveau: z.string().optional(),
  duree: z.string().optional(),
  public: z.string().optional(),
  environnement: z.string().optional(),
  statut: z.string().optional(),
});

export const collections = {
  docs: defineCollection({
    loader: docsLoader(),
    schema: docsSchema({ extend: z.object({ atelier: atelier.optional() }) }),
  }),
};
