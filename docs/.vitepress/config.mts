import { defineConfig } from "vitepress";
import { withMermaid } from "vitepress-plugin-mermaid";

const guide = [
  {
    text: "Getting started",
    items: [
      { text: "Introduction", link: "/guide/" },
      { text: "Installation", link: "/guide/installation" },
      { text: "Quick tour", link: "/guide/quick-tour" },
    ],
  },
  {
    text: "Using abcql",
    items: [
      { text: "Datasources", link: "/guide/datasources" },
      { text: "Running queries", link: "/guide/running-queries" },
      { text: "Persistent sessions", link: "/guide/sessions" },
      { text: "Results panel", link: "/guide/results" },
      { text: "Datasource tree", link: "/guide/tree" },
      { text: "Language features", link: "/guide/language-features" },
      { text: "Query history", link: "/guide/history" },
      { text: "Exporting results", link: "/guide/export" },
      { text: "Troubleshooting", link: "/guide/troubleshooting" },
    ],
  },
];

const reference = [
  {
    text: "Reference",
    items: [
      { text: "Configuration options", link: "/reference/configuration" },
      { text: "Commands", link: "/reference/commands" },
      { text: "Keymaps", link: "/reference/keymaps" },
      { text: "Highlight groups", link: "/reference/highlights" },
      { text: "Backend CLI & protocol", link: "/reference/backend-protocol" },
      { text: "Feature status", link: "/reference/feature-status" },
    ],
  },
];

const architecture = [
  {
    text: "System design",
    items: [
      { text: "Overview", link: "/architecture/" },
      { text: "Go backend", link: "/architecture/backend" },
      { text: "Lua plugin", link: "/architecture/lua-plugin" },
      { text: "Language server", link: "/architecture/language-server" },
      { text: "UI layout & state", link: "/architecture/ui" },
      { text: "Security model", link: "/architecture/security" },
    ],
  },
  {
    text: "Processes",
    items: [
      { text: "Query lifecycle", link: "/processes/query-lifecycle" },
      { text: "Datasource resolution", link: "/processes/datasource-resolution" },
      { text: "Configuration loading", link: "/processes/configuration-loading" },
      { text: "Persistent session lifecycle", link: "/processes/session-lifecycle" },
      { text: "Schema loading", link: "/processes/schema-loading" },
      { text: "History storage", link: "/processes/history-storage" },
      { text: "Export flow", link: "/processes/export-flow" },
    ],
  },
  {
    text: "Development",
    items: [
      { text: "Development setup", link: "/development/" },
      { text: "Testing", link: "/development/testing" },
      { text: "Adding a database engine", link: "/development/adding-an-engine" },
      { text: "Adding a backend command", link: "/development/adding-a-command" },
      { text: "Versioning & releases", link: "/development/releasing" },
    ],
  },
];

export default withMermaid(
  defineConfig({
    title: "abcql.nvim",
    description: "A Better Client for Query Languages — a database client inside Neovim",
    cleanUrls: true,
    lastUpdated: true,
    themeConfig: {
      nav: [
        { text: "User guide", link: "/guide/", activeMatch: "/guide/" },
        { text: "Reference", link: "/reference/configuration", activeMatch: "/reference/" },
        {
          text: "Architecture",
          link: "/architecture/",
          activeMatch: "/(architecture|processes|development)/",
        },
        {
          text: "Changelog",
          link: "https://github.com/cristianradulescu/abcql.nvim/blob/main/CHANGELOG.md",
        },
      ],
      sidebar: {
        "/guide/": guide,
        "/reference/": reference,
        "/architecture/": architecture,
        "/processes/": architecture,
        "/development/": architecture,
      },
      outline: [2, 3],
      search: { provider: "local" },
      socialLinks: [{ icon: "github", link: "https://github.com/cristianradulescu/abcql.nvim" }],
      editLink: {
        pattern: "https://github.com/cristianradulescu/abcql.nvim/edit/main/docs/:path",
      },
    },
    mermaid: {},
    vite: {
      // mermaid is one large client chunk; that is expected
      build: { chunkSizeWarningLimit: 4000 },
      // The dev server serves mermaid's ESM chunks as-is, and they import CommonJS packages
      // (fastdom, ...) that only work once pre-bundled; without this the dev page stays blank.
      optimizeDeps: { include: ["mermaid"] },
    },
  }),
);
