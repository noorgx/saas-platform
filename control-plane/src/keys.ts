// API key minting. A key is `sk_<prefix>.<secret>`; only the SHA-256 of the whole key is stored, matching
// the Rust ingest service's verification. The plaintext is returned to the caller once and never stored.
import crypto from 'node:crypto';

export interface MintedKey {
  prefix: string;
  hash: string;
  plaintext: string;
}

export function mintKey(): MintedKey {
  const prefix = 'sk_' + crypto.randomBytes(6).toString('hex');
  const secret = crypto.randomBytes(16).toString('hex');
  const plaintext = `${prefix}.${secret}`;
  const hash = crypto.createHash('sha256').update(plaintext).digest('hex');
  return { prefix, hash, plaintext };
}
