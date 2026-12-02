import { x25519 } from '@noble/curves/ed25519';
import { chacha20poly1305 } from '@noble/ciphers/chacha';
import { hkdf } from '@noble/hashes/hkdf';
import { hmac } from '@noble/hashes/hmac';
import { sha256 } from '@noble/hashes/sha256';
import { concatBytes, utf8ToBytes } from '@noble/hashes/utils';

const sessionKeyBytes = 32;
const nonceBytes = 12;

export interface PairingKeys {
  readonly privateKey: Uint8Array;
  readonly publicKey: Uint8Array;
}

export interface PairingDerivation {
  readonly sessionKey: Uint8Array;
  readonly transcript: Uint8Array;
  readonly code: string;
}

export function pairingKeysFromPrivateKey(privateKey: Uint8Array): PairingKeys {
  return { privateKey, publicKey: x25519.getPublicKey(privateKey) };
}

export function newPairingKeys(): PairingKeys {
  return pairingKeysFromPrivateKey(x25519.utils.randomPrivateKey());
}

export function derivePairing(
  keys: PairingKeys,
  hostPublicKey: Uint8Array,
): PairingDerivation {
  const secret = x25519.getSharedSecret(keys.privateKey, hostPublicKey);
  const transcript = concatBytes(keys.publicKey, hostPublicKey);
  const salt = sha256(transcript);

  const sessionKey = hkdf(
    sha256,
    secret,
    salt,
    utf8ToBytes('cadenza-pair-v2 session'),
    sessionKeyBytes,
  );

  const codeBytes = hkdf(
    sha256,
    secret,
    salt,
    utf8ToBytes('cadenza-pair-v2 code'),
    4,
  );

  const value = new DataView(
    codeBytes.buffer,
    codeBytes.byteOffset,
    4,
  ).getUint32(0);

  return {
    sessionKey,
    transcript,
    code: String(value % 1_000_000).padStart(6, '0'),
  };
}

export function remoteConfirmation(derivation: PairingDerivation): Uint8Array {
  return hmac(
    sha256,
    derivation.sessionKey,
    concatBytes(derivation.transcript, utf8ToBytes('remote')),
  );
}

export function openSealedToken(
  sealed: Uint8Array,
  sessionKey: Uint8Array,
): string {
  const nonce = sealed.slice(0, nonceBytes);
  const ciphertext = sealed.slice(nonceBytes);
  const plaintext = chacha20poly1305(sessionKey, nonce).decrypt(ciphertext);

  return new TextDecoder().decode(plaintext);
}
