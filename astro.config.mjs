// @ts-check
import { defineConfig } from 'astro/config';
import tailwindcss from '@tailwindcss/vite';
import sitemap from '@astrojs/sitemap';

// Personal site, deployed to a GitHub Pages *user* site:
//   https://danielhttsai.github.io/   (repo: danielhttsai.github.io)
// User sites serve from the domain root, so the base path is '/'.
export default defineConfig({
  site: 'https://danielhttsai.github.io',
  base: '/',
  trailingSlash: 'ignore',
  integrations: [
    // The phenotype library's per-entry fragments are fetched by the page, not pages to index.
    sitemap({ filter: (page) => !page.includes('/tools/phenotypes/body/') }),
  ],
  vite: {
    plugins: [tailwindcss()],
  },
});
