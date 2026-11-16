// End-to-end encryption core (plan 2026-11-15-e2e-encryption, phase E1).
// Normative spec: shared/crypto/SPEC.md. Vectors: shared/crypto/vectors.
// WebCrypto only; nothing here is wired into sync or the UI yet.
export { CryptoError } from './errors'
export type { CryptoErrorCode } from './errors'
export { configureCrypto } from './provider'
export type { CryptoProvider } from './provider'
export type { SecretKey } from './secretKey'
export { generateSecretKey, generateAccountId, formatSecretKey, parseSecretKey, isAccountId } from './secretKey'
export { preparePassword, deriveAuk, PBKDF2_ITERATIONS } from './kdf'
export type { Keyset, KeysetState, VaultKeyEntry, UnlockResult, KeysetProgress, RekeyCompletion } from './keyset'
export {
  Vault,
  KEYSET_FORMAT,
  NO_PROGRESS,
  parseKeyset,
  createKeyset,
  unlockKeyset,
  changeSecrets,
  rotateVaultKey,
  rekeyKeyset,
  dropRetiredKeys,
  vaultFromRawKeys,
  checkKeysetProgress,
  advanceProgress,
  retiredKids,
  effectiveRetiredKids,
  kidsToForget,
} from './keyset'
export type { ItemType, FieldName, ItemRef, FileMeta } from './envelope'
export {
  isEnvelope,
  classifyField,
  readField,
  rekeyItem,
  itemKeyFingerprint,
  newItemKey,
  sealField,
  openField,
  openItemKey,
  envelopeKid,
  encodeFileMeta,
  decodeFileMeta,
} from './envelope'
export type { BlobKind, BlobRef } from './blob'
export { RVB1_MAGIC, CHUNK_SIZE, isRvb1, encryptBlob, decryptBlob, rekeyBlob, checkBlobKey, blobKeyCheckLength } from './blob'
export type { SetupPayload } from './setupQr'
export { formatSetupQr, parseSetupQr } from './setupQr'
export type { RekeyLedger, ItemJob, BlobJob, ServerBlob } from './rekey'
export {
  beginRekey,
  restoreLedger,
  parseLedger,
  prepareItem,
  reopenItem,
  onFieldsPushed,
  onFieldsConflict,
  blobStep,
  confirmBlob,
  oldBlobDeletable,
  finishItem,
  markGone,
  trackBlob,
  verifyRekeyComplete,
} from './rekey'
