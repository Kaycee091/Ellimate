// Builds the REAL dashboard with src/api.ts swapped for fake-api.ts, into
// dist-harness/ (git-ignored, never deployed), for screenshots.
import { defineConfig } from "vite";
import { fileURLToPath } from "node:url";

const fake = fileURLToPath(new URL("./fake-api.ts", import.meta.url));
export default defineConfig({
  root: fileURLToPath(new URL("../..", import.meta.url)),
  build: { outDir: "dist-harness", emptyOutDir: true },
  preview: { port: 8099, strictPort: true },
  plugins: [{
    name: "fake-api",
    enforce: "pre",
    resolveId(source, importer) {
      if (importer && /[\/]src[\/]/.test(importer) && /(^|\/)api(\.ts)?$/.test(source) && source.startsWith(".")) return fake;
      return null;
    },
  }],
});
