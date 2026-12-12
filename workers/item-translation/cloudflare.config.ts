import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "nonanona-item-translation",
    compatibilityDate: "2026-11-18",
    // Supabase 인증 요청의 redirect: "error"는 2026-12-22 이전 호환성 날짜에서 이 플래그가 필요하다.
    // https://developers.cloudflare.com/changelog/post/2026-11-28-fetch-redirect-error/
    compatibilityFlags: ["fetch_redirect_error"],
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
