import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { viteStaticCopy } from "vite-plugin-static-copy";

const host = process.env.TAURI_DEV_HOST;

export default defineConfig({
  plugins: [react(), viteStaticCopy({
    targets: [{
      src: "node_modules/@mkljczk/bergamot-translator/worker/*.{js,wasm}",
      dest: "reader-translation",
    }],
  })],
  clearScreen: false,
  optimizeDeps: { entries: ["index.html"] },
  server: {
    port: 1420,
    strictPort: true,
    host: host || false,
    hmr: host
      ? {
          protocol: "ws",
          host,
          port: 1421,
        }
      : undefined,
    watch: {
      ignored: ["**/src-tauri/**", "**/crates/**"],
    },
  },
  build: {
    target: ["es2022", "chrome105", "safari15"],
    minify: !process.env.TAURI_ENV_DEBUG ? "esbuild" : false,
    sourcemap: !!process.env.TAURI_ENV_DEBUG,
    rollupOptions: {
      // Bergamot dynamically imports its Node fallback only when window.Worker
      // is absent. Both supported WebViews use the bundled browser worker.
      external: (id, importer) => id === "node:worker_threads" &&
        !!importer?.replace(/\\/g, "/").endsWith("/@mkljczk/bergamot-translator/translator.js"),
      output: {
        manualChunks(id) {
          const normalized = id.replace(/\\/g, "/");
          if (/\/node_modules\/(?:react|react-dom|scheduler)\//.test(normalized)) {
            return "react-runtime";
          }
          if (/\/node_modules\/katex\//.test(normalized)) {
            return "katex";
          }
          if (/\/node_modules\/marked\//.test(normalized)) {
            return "marked";
          }
        },
      },
    },
  },
});
