// The cross-language test: TypeScript (shared/notesEngine/src/crypto), Rust (this crate's
// `cross` example) and Swift (shared/crypto/swift `ravencrypto-cross`). Run from the repo root:
//   desktop/node_modules/.bin/vitest run --config shared/crypto/rust/cross/vitest.config.mjs
// (`npm run test:crypto` does that after the three suites).
import { fileURLToPath } from 'node:url'

export default {
  root: fileURLToPath(new URL('.', import.meta.url)),
  test: {
    environment: 'node',
    include: ['cross.test.ts'],
    testTimeout: 120_000,
    hookTimeout: 900_000,
  },
}
