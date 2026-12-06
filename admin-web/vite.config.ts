import { defineConfig } from "vite";

export default defineConfig({
  build: { outDir: "dist", sourcemap: false, target: "es2022" },
  server: { port: 8097, strictPort: true },
  preview: { port: 8098, strictPort: true },
});
