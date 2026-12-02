import { encodePairConfirm } from '../protocol/encode';
import {
  derivePairing,
  newPairingKeys,
  openSealedToken,
  remoteConfirmation,
  type PairingDerivation,
  type PairingKeys,
} from './pairingKeyExchange';

export const pairingMismatchMessage =
  'The codes did not match. Scan the QR code in Cadenza Host again.';

export class PairingExchange {
  private readonly keys: PairingKeys;
  private derivation: PairingDerivation | null = null;

  constructor(keys: PairingKeys = newPairingKeys()) {
    this.keys = keys;
  }

  get publicKeyBase64(): string {
    return toBase64(this.keys.publicKey);
  }

  challenge(hostPublicKeyBase64: string): string {
    this.derivation = derivePairing(this.keys, fromBase64(hostPublicKeyBase64));

    return this.derivation.code;
  }

  confirmationFrame(): string {
    return encodePairConfirm(
      toBase64(remoteConfirmation(this.requireDerivation())),
    );
  }

  openToken(sealedBase64: string | null | undefined): string | null {
    if (!sealedBase64 || this.derivation === null) return null;

    try {
      return openSealedToken(
        fromBase64(sealedBase64),
        this.derivation.sessionKey,
      );
    } catch {
      return null;
    }
  }

  private requireDerivation(): PairingDerivation {
    if (this.derivation === null) {
      throw new Error('The pairing code has not been derived yet.');
    }

    return this.derivation;
  }
}

function toBase64(bytes: Uint8Array): string {
  let binary = '';

  for (const byte of bytes) binary += String.fromCharCode(byte);

  return btoa(binary);
}

function fromBase64(value: string): Uint8Array {
  return Uint8Array.from(atob(value), (character) => character.charCodeAt(0));
}
