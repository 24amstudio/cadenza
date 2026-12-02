import { describe, expect, test } from 'bun:test';
import { chacha20poly1305 } from '@noble/ciphers/chacha';
import { bytesToHex } from '@noble/hashes/utils';
import {
  derivePairing,
  openSealedToken,
  pairingKeysFromPrivateKey,
  remoteConfirmation,
} from '../app/lib/host/pairingKeyExchange';

const remoteKeys = pairingKeysFromPrivateKey(new Uint8Array(32).fill(1));
const hostKeys = pairingKeysFromPrivateKey(new Uint8Array(32).fill(2));

describe('pairingKeyExchange', () => {
  test('fixed keys derive the same public keys, code, session key, and confirmation as the Swift and Android remotes', () => {
    expect(bytesToHex(remoteKeys.publicKey)).toBe(
      'a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209',
    );
    expect(bytesToHex(hostKeys.publicKey)).toBe(
      'ce8d3ad1ccb633ec7b70c17814a5c76ecd029685050d344745ba05870e587d59',
    );

    const derivation = derivePairing(remoteKeys, hostKeys.publicKey);

    expect(derivation.code).toBe('502163');
    expect(bytesToHex(derivation.sessionKey)).toBe(
      'e2d40f12dff69be8a93e7ecfd7cf37383c700cea1d5b5f56c93b39703bf5a69d',
    );
    expect(bytesToHex(remoteConfirmation(derivation))).toBe(
      'c5cf62ea07e0348992be5df261b083f769a3c1e6b554fde9ed249b4da05ee623',
    );
  });

  test('an interposed host key derives a different session', () => {
    const interloper = pairingKeysFromPrivateKey(new Uint8Array(32).fill(3));

    expect(
      bytesToHex(derivePairing(remoteKeys, interloper.publicKey).sessionKey),
    ).not.toBe(
      bytesToHex(derivePairing(remoteKeys, hostKeys.publicKey).sessionKey),
    );
  });

  test('a token sealed in the host format opens to its text', () => {
    const derivation = derivePairing(remoteKeys, hostKeys.publicKey);

    const nonce = new Uint8Array(12).fill(4);

    const sealed = new Uint8Array([
      ...nonce,
      ...chacha20poly1305(derivation.sessionKey, nonce).encrypt(
        new TextEncoder().encode('device-token'),
      ),
    ]);

    expect(openSealedToken(sealed, derivation.sessionKey)).toBe('device-token');
  });
});
