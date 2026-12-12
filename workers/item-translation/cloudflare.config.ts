import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "nonanona-item-translation",
    compatibilityDate: "2026-11-18",
    entrypoint: "index.mjs",
    workersDev: false,
    previewUrls: false,
    observability: {
      logs: {
        enabled: true,
        invocationLogs: false,
      },
    },
    env: {
      AI: bindings.ai({}),
      USER_TRANSLATION_LIMIT: bindings.rateLimit({
        namespace: "731904",
        simple: {
          limit: 10,
          period: 60,
        },
      }),
    },
  },
});
