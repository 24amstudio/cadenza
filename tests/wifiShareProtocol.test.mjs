import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import common from '../shared/protocol/v1/common.schema.json' with { type: 'json' };
import clipboard from '../shared/protocol/v1/clipboard.schema.json' with { type: 'json' };
import media from '../shared/protocol/v1/media.schema.json' with { type: 'json' };
import session from '../shared/protocol/v1/session.schema.json' with { type: 'json' };
import sing from '../shared/protocol/v1/sing.schema.json' with { type: 'json' };
import state from '../shared/protocol/v1/state.schema.json' with { type: 'json' };
import browse from '../shared/protocol/v1/browse.schema.json' with { type: 'json' };
import status from '../shared/protocol/v1/status.schema.json' with { type: 'json' };
import wifi from '../shared/protocol/v1/wifi.schema.json' with { type: 'json' };

const ajv = new Ajv2020({ strict: true, allErrors: true });

for (const schema of [
  common,
  state,
  browse,
  media,
  clipboard,
  status,
  wifi,
  sing,
]) {
  ajv.addSchema(schema);
}

const validateSession = ajv.compile(session);

const frame = {
  version: 1,
  type: 'wifi.share',
  request_id: '00000000-0000-4000-8000-000000000051',
  wifi_share: {
    ssid: 'Hotel_5G',
    bssid: '12:34:56:78:9a:bc',
    security_type: 'WPA2',
    sealed_passphrase: 'A'.repeat(56),
    is_hotspot: false,
  },
};

test('a Wi-Fi share carries a sealed passphrase and its network identity', () => {
  assert.equal(
    validateSession(frame),
    true,
    JSON.stringify(validateSession.errors),
  );
});

test('a Wi-Fi share refuses a plaintext passphrase and unknown security types', () => {
  const plain = {
    ...frame,
    wifi_share: { ...frame.wifi_share, passphrase: 'hunter22' },
  };

  assert.equal(validateSession(plain), false);

  const weak = structuredClone(frame);

  weak.wifi_share.security_type = 'WEP';

  assert.equal(validateSession(weak), false);
});
