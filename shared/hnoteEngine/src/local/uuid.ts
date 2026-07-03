import * as Crypto from 'expo-crypto'

// Hermes has no global crypto.randomUUID — go through expo-crypto.
export function randomUUID(): string {
  return Crypto.randomUUID()
}
