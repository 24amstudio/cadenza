import assert from 'node:assert/strict';
import test from 'node:test';
import { Ajv2020 } from 'ajv/dist/2020.js';
import peer from '../shared/protocol/v1/peer.schema.json' with { type: 'json' };

const ajv = new Ajv2020({ strict: true, allErrors: true });

ajv.addSchema(peer);

const validatePeer = ajv.getSchema(
  'urn:cadence:protocol:v1:peer#/$defs/peerSession',
);

assert.ok(validatePeer);

const validateReachability = ajv.getSchema(
  'urn:cadence:protocol:v1:peer#/$defs/hostReachability',
);

assert.ok(validateReachability);

const peerSession = {
  peerId: '00000000-0000-4000-8000-000000000031',
  displayName: 'MacBook Pro',
  ed25519PublicKey: 'A'.repeat(43) + '=',
  discoveryKey: 'AAAAAAAAAAAAAAAAAAAAAA==',
  wifiMacAddresses: ['aa:bb:cc:dd:ee:ff'],
  trustRole: 'controller',
  pairedAtMs: 1796134800000,
};

test('a peer session carries the identity and discovery key the Remote needs', () => {
  assert.equal(
    validatePeer(peerSession),
    true,
    JSON.stringify(validatePeer.errors),
  );
  const { discoveryKey: _omitted, ...withoutKey } = peerSession;
  assert.equal(validatePeer(withoutKey), false);
});

test('a peer session rejects an unknown trust role and extra fields', () => {
  assert.equal(
    validatePeer({ ...peerSession, trustRole: 'administrator' }),
    false,
  );
  assert.equal(validatePeer({ ...peerSession, legacyName: 'x' }), false);
});

test('host reachability accepts a hotspot-only host with no IPv4 address', () => {
  const reachability = {
    ipv4: null,
    ipv6LinkLocal: 'fe80::1a2b:3c4d:5e6f',
    wsPort: 8765,
    ssidSha256: 'ab'.repeat(32),
    hostVersion: '0.5.0',
    isAsleep: false,
  };

  assert.equal(
    validateReachability(reachability),
    true,
    JSON.stringify(validateReachability.errors),
  );
  assert.equal(validateReachability({ ...reachability, wsPort: 70000 }), false);
});
