import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import browse from '../shared/protocol/v1/browse.schema.json' with { type: 'json' };
import clipboardSchema from '../shared/protocol/v1/clipboard.schema.json' with { type: 'json' };
import common from '../shared/protocol/v1/common.schema.json' with { type: 'json' };
import media from '../shared/protocol/v1/media.schema.json' with { type: 'json' };
import session from '../shared/protocol/v1/session.schema.json' with { type: 'json' };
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
