export const handshakeTimeoutMs = 8_000;

// The Host gates dispatch by the deadline, then gives a dispatched playback change up to 2 s to verify it. A result that
// still has not arrived after both windows is looked up with command.status, which frees the controls. A late result is still shown.
export const commandSettleMs = 4_000;

const reconnectDelaysMs = [1_000, 2_000, 4_000, 8_000, 16_000, 30_000];

export function reconnectDelayMs(attempt: number): number {
  const index = Math.min(attempt - 1, reconnectDelaysMs.length - 1);

  return reconnectDelaysMs[index] ?? 30_000;
}
