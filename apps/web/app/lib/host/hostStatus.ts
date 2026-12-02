import type { HostPower } from '../protocol/decode';
import type { HostChange } from './clientTypes';

export type HostStatusView = {
  power: HostPower | null;
  thermal: string | null;
};

export function hostStatusChange(message: {
  hostPower: HostPower | null;
  hostThermal: string | null;
}): HostChange {
  return {
    kind: 'hostStatus',
    power: message.hostPower,
    thermal: message.hostThermal,
  };
}

export function hostStatusLine(status: HostStatusView | null): string | null {
  const parts: string[] = [];

  if (status?.power) {
    const { batteryPercent, charging } = status.power;

    parts.push(
      charging ? `${batteryPercent}% charging` : `${batteryPercent}% battery`,
    );
  }

  if (status?.thermal) {
    parts.push(`Thermal pressure ${thermalLabel(status.thermal)}`);
  }

  return parts.length > 0 ? parts.join(' · ') : null;
}

function thermalLabel(level: string): string {
  if (level === 'fair') return 'Fair';

  if (level === 'serious') return 'Serious';

  if (level === 'critical') return 'Critical';

  return 'Nominal';
}
