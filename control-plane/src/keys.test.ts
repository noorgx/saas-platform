import { test } from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { mintKey } from './keys.js';

test('minted key hash matches sha256 of plaintext (what ingest verifies)', () => {
  const k = mintKey();
  assert.ok(k.plaintext.startsWith(k.prefix + '.'));
  assert.equal(k.hash, crypto.createHash('sha256').update(k.plaintext).digest('hex'));
  assert.notEqual(mintKey().plaintext, mintKey().plaintext);
});
