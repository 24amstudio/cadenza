import { describe, expect, test } from 'bun:test';
import { hostStatusLine } from '../app/lib/host/hostStatus';

describe('hostStatusLine', () => {
  test('a host reports its battery and thermal pressure together', () => {
    expect(
      hostStatusLine({
        power: { batteryPercent: 84, charging: false },
        thermal: 'fair',
      }),
    ).toBe('84% battery · Thermal pressure Fair');
    expect(
      hostStatusLine({
        power: { batteryPercent: 60, charging: true },
        thermal: 'nominal',
      }),
    ).toBe('60% charging · Thermal pressure Nominal');
  });

  test('a host without a battery shows only its thermal pressure, and nothing when neither is known', () => {
    expect(hostStatusLine({ power: null, thermal: 'serious' })).toBe(
      'Thermal pressure Serious',
    );
    expect(hostStatusLine({ power: null, thermal: null })).toBeNull();
    expect(hostStatusLine(null)).toBeNull();
  });
});
