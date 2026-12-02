import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import common from '../shared/protocol/v1/common.schema.json' with { type: 'json' };
import status from '../shared/protocol/v1/status.schema.json' with { type: 'json' };

const ajv = new Ajv2020({ strict: true, allErrors: true });

ajv.addSchema(common);

ajv.addSchema(status);

const validateStatus = ajv.compile({
  $ref: 'urn:cadence:protocol:v1:status#/$defs/status',
});

const host = {
  reported_at_ms: 1796134805120,
  device: 'host',
  power: { battery_percent: 84, charging: false, source: 'battery' },
  thermal: 'fair',
  paths: [{ transport: 'lan', state: 'connected' }],
};

test('a host status carries its battery and thermal pressure', () => {
  assert.equal(
    validateStatus(host),
    true,
    JSON.stringify(validateStatus.errors),
  );
});

test('a host status refuses an unknown thermal level', () => {
  assert.equal(validateStatus({ ...host, thermal: 'boiling' }), false);
});
