import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

const core = process.env.CORE_URL ?? "http://localhost:8080";

export default defineConfig({
  plugins: [react()],
  // changeOrigin is off so the core sees the same Host and Origin.
  server: { proxy: { "/api": { target: core, changeOrigin: false } } },
});
