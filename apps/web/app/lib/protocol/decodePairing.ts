import type { HostMessage } from './decode';
import { objectField, stringField, type JsonObject } from './json';

export function decodePairChallengeMessage(
  object: JsonObject,
): HostMessage | null {
  const challenge = objectField(object, 'pair_challenge');

  const hostPublicKey =
    challenge === null ? null : stringField(challenge, 'host_public_key');

  return hostPublicKey === null
    ? null
    : { type: 'pair.challenge', hostPublicKey };
}
