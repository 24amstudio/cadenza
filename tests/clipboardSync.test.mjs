import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import browse from '../shared/protocol/v1/browse.schema.json' with { type: 'json' };
import clipboardSchema from '../shared/protocol/v1/clipboard.schema.json' with { type: 'json' };
import statusSchema from '../shared/protocol/v1/status.schema.json' with { type: 'json' };
import common from '../shared/protocol/v1/common.schema.json' with { type: 'json' };
import media from '../shared/protocol/v1/media.schema.json' with { type: 'json' };
import session from '../shared/protocol/v1/session.schema.json' with { type: 'json' };
import sing from '../shared/protocol/v1/sing.schema.json' with { type: 'json' };
import state from '../shared/protocol/v1/state.schema.json' with { type: 'json' };
import wifi from '../shared/protocol/v1/wifi.schema.json' with { type: 'json' };

const ajv = new Ajv2020({ strict: true, allErrors: true });

for (const schema of [
  common,
  state,
  browse,
  media,
  clipboardSchema,
  statusSchema,
  sing,
  wifi,
]) {
  ajv.addSchema(schema);
}

const validateSession = ajv.compile(session);

const clipboard = {
  clip_id: '00000000-0000-4000-8000-000000000011',
  origin_device_id: '00000000-0000-4000-8000-000000000012',
  sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  mime_type: 'text/plain',
  encoding: 'utf8',
  payload: 'abc',
  timestamp_ms: 1796134805120,
};

const frame = (overrides = {}) => ({
  version: 1,
  type: 'clipboard.sync',
  clipboard: { ...clipboard, ...overrides },
});

test('a text clipboard frame carries exactly its identity, digest, and payload', () => {
  assert.equal(
    validateSession(frame()),
    true,
    JSON.stringify(validateSession.errors),
  );
});

test('clipboard sync refuses images, other encodings, malformed digests, and extra fields', () => {
  assert.equal(validateSession(frame({ mime_type: 'image/webp' })), false);
  assert.equal(validateSession(frame({ encoding: 'zlib_base64' })), false);
  assert.equal(validateSession(frame({ sha256: 'ABC' })), false);
  assert.equal(validateSession(frame({ extra: true })), false);
});

test('a clipboard frame must carry its clipboard object', () => {
  assert.equal(validateSession({ version: 1, type: 'clipboard.sync' }), false);
});
