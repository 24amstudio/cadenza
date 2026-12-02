import type { Ref } from 'vue';

import type { CommandResult } from '../protocol/types';

export const volumeSettleMs = 2_000;

// A mode the person just set stays on screen until the Host reports it. A change that did not apply is dropped at once,
// and one that did apply is dropped after a short wait if the Host's own report never matches.
export function releaseTarget<Value>(
  target: Ref<Value | null>,
  reported: () => Value | undefined,
  result: CommandResult,
): void {
  if (result.outcome !== 'applied' || reported() === target.value) {
    target.value = null;

    return;
  }

  const held = target.value;

  setTimeout(() => {
    if (target.value === held) target.value = null;
  }, volumeSettleMs);
}
