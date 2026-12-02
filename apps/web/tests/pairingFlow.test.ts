import { describe, expect, test } from 'bun:test';
import { PairingExchange } from '../app/lib/host/pairingFlow';
import {
  derivePairing,
  pairingKeysFromPrivateKey,
  remoteConfirmation,
} from '../app/lib/host/pairingKeyExchange';

const remoteKeys = pairingKeysFromPrivateKey(new Uint8Array(32).fill(1));
const hostKeys = pairingKeysFromPrivateKey(new Uint8Array(32).fill(2));
const hostPublicKey = Buffer.from(hostKeys.publicKey).toString('base64');

describe('PairingExchange', () => {
  test('shows the code the Host derives and confirms with the matching proof', () => {
    const exchange = new PairingExchange(remoteKeys);
    const code = exchange.challenge(hostPublicKey);
    const expected = derivePairing(remoteKeys, hostKeys.publicKey);

    expect(code).toBe('502163');
    expect(code).toBe(expected.code);

    const frame = JSON.parse(exchange.confirmationFrame());

    expect(frame.type).toBe('pair.confirm');
    expect(frame.pair_confirm.confirmation).toBe(
      Buffer.from(remoteConfirmation(expected)).toString('base64'),
    );
  });

  test('opens no token before the challenge or when the sealed token is damaged', () => {
    const exchange = new PairingExchange(remoteKeys);

    expect(exchange.openToken('AAAA')).toBeNull();
    expect(exchange.openToken(null)).toBeNull();

    exchange.challenge(hostPublicKey);

    expect(exchange.openToken('AAAA')).toBeNull();
  });
});
