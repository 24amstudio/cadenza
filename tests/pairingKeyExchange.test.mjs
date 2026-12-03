import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import browse from '../shared/protocol/v1/browse.schema.json' with { type: 'json' };
import clipboardSchema from '../shared/protocol/v1/clipboard.schema.json' with { type: 'json' };
import common from '../shared/protocol/v1/common.schema.json' with { type: 'json' };
import media from '../shared/protocol/v1/media.schema.json' with { type: 'json' };
import session from '../shared/protocol/v1/session.schema.json' with { type: 'json' };
import sing from '../shared/protocol/v1/sing.schema.json' with { type: 'json' };
import state from '../shared/protocol/v1/state.schema.json' with { type: 'json' };
import statusSchema from '../shared/protocol/v1/status.schema.json' with { type: 'json' };
import wifi from '../shared/protocol/v1/wifi.schema.json' with { type: 'json' };

const ajv = new Ajv2020({ strict: true, allErrors: true });

for (const schema of [
  common,
  state,
  browse,
  media,
  clipboardSchema,
  wifi,
  statusSchema,
  sing,
]) {
  ajv.addSchema(schema);
}

const validateSession = ajv.compile(session);

const keyExchange = Buffer.alloc(32, 7).toString('base64');
const secret = 's'.repeat(40);

test('a key-exchange pairing carries its invitation secret and the Remote key', () => {
  const frame = {
    version: 1,
    type: 'pair',
    pair: { name: 'Pixel', secret, key_exchange: keyExchange },
  };

  assert.equal(
    validateSession(frame),
    true,
    JSON.stringify(validateSession.errors),
  );
});

test('a pairing confirmation must carry its MAC and nothing else', () => {
  assert.equal(
    validateSession({
      version: 1,
      type: 'pair.confirm',
      pair_confirm: { confirmation: 'bWFj' },
    }),
    true,
  );
  assert.equal(validateSession({ version: 1, type: 'pair.confirm' }), false);
  assert.equal(
    validateSession({
      version: 1,
      type: 'pair.confirm',
      pair_confirm: { confirmation: 'bWFj', extra: true },
    }),
    false,
  );
});

test('Bluetooth PIN pairing requires an X25519 key exchange', () => {
  assert.equal(
    validateSession({
      version: 1,
      type: 'pair',
      pair: { name: 'Pixel', pin: '1234', key_exchange: keyExchange },
    }),
    true,
  );
  assert.equal(
    validateSession({
      version: 1,
      type: 'pair',
      pair: { name: 'Pixel', pin: '1234' },
    }),
    false,
  );
});

test('challenge authentication frames contain no bearer token field', () => {
  const requestId = '00000000-0000-4000-8000-000000000001';
  const remoteId = '00000000-0000-4000-8000-000000000002';
  const nonce = Buffer.alloc(32).toString('base64');
  const proof = Buffer.alloc(32).toString('base64');

  const frames = [
    {
      version: 1,
      type: 'auth.start',
      request_id: requestId,
      auth_start: { remote_id: remoteId },
    },
    {
      version: 1,
      type: 'auth.challenge',
      request_id: requestId,
      auth_challenge: { nonce },
    },
    {
      version: 1,
      type: 'auth.proof',
      request_id: requestId,
      auth_proof: { remote_id: remoteId, last_credit_sequence: 0, proof },
    },
  ];

  assert.ok(frames.every((frame) => validateSession(frame)));
  assert.ok(
    frames.every((frame) => {
      const auth = frame.auth_start ?? frame.auth_challenge ?? frame.auth_proof;

      return auth && !Object.hasOwn(auth, 'token');
    }),
  );
  assert.equal(
    validateSession({
      version: 1,
      type: 'auth.proof',
      request_id: requestId,
      auth_proof: {
        remote_id: remoteId,
        last_credit_sequence: 0,
        proof,
        token: 's'.repeat(44),
      },
    }),
    false,
  );
});
