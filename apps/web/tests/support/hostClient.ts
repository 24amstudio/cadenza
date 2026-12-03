import {
  HostClient,
  type HostChange,
  type HostClientOptions,
  type SocketLike,
} from '../../app/lib/host/client';
import type {
  CredentialStore,
  StoredCredential,
} from '../../app/lib/host/credentials';
import {
  counterField,
  isJsonObject,
  objectField,
  parseJson,
  type JsonObject,
  type JsonValue,
} from '../../app/lib/protocol/json';
import type { CommandResult } from '../../app/lib/protocol/types';

export const remoteId = '3f1c2a2e-7b6d-4c1e-9a1f-2d3e4f5a6b7c';
export const epoch = '6e4f9a10-1111-4222-8333-444455556666';
export const occurrenceId = '0a0b0c0d-1111-4222-8333-444455556666';
export const token = 'T'.repeat(43);
export const hostOffsetMs = 1_000;

type Message = { [key: string]: JsonValue | undefined };

export function socketAt(sockets: FakeSocket[], index: number): FakeSocket {
  const socket = sockets[index];

  if (socket === undefined) throw new Error(`No socket at index ${index}`);

  return socket;
}

export class FakeSocket implements SocketLike {
  onOpen: (() => void) | null = null;
  onMessage: ((text: string) => void) | null = null;
  onClose: (() => void) | null = null;
  readonly frames: JsonObject[] = [];
  readonly url: string;
  closed = false;

  constructor(url = '') {
    this.url = url;
  }

  send(text: string): void {
    const value = parseJson(text);

    if (value !== null && isJsonObject(value)) this.frames.push(value);
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    this.onClose?.();
  }

  open(): void {
    this.onOpen?.();
  }

  serverDrop(): void {
    this.close();
  }

  // Undefined fields are omitted by JSON.stringify, matching frames that carry no value for that key.
  receive(message: Message): void {
    this.onMessage?.(JSON.stringify({ version: 1, ...message }));
  }

  framesOfType(type: string): JsonObject[] {
    return this.frames.filter((frame) => frame.type === type);
  }
}

export class Clock {
  now = 0;
  private tasks: { at: number; run: () => void; cancelled: boolean }[] = [];

  schedule = (callback: () => void, delayMs: number): (() => void) => {
    const task = { at: this.now + delayMs, run: callback, cancelled: false };
    this.tasks.push(task);

    return () => {
      task.cancelled = true;
    };
  };

  advance(ms: number): void {
    const target = this.now + ms;

    for (;;) {
      const due = this.tasks
        .filter((task) => !task.cancelled && task.at <= target)
        .sort((first, second) => first.at - second.at)[0];

      if (due === undefined) break;
      this.now = due.at;
      this.tasks = this.tasks.filter((task) => task !== due);
      due.run();
    }

    this.now = target;
  }
}

export class MemoryCredentials implements CredentialStore {
  value: StoredCredential | null = null;
  read(): StoredCredential | null {
    return this.value;
  }
  write(credential: StoredCredential): void {
    this.value = credential;
  }
  clear(): void {
    this.value = null;
  }
}

export interface Harness<Client extends HostClient = HostClient> {
  client: Client;
  sockets: FakeSocket[];
  changes: HostChange[];
  clock: Clock;
  credentials: MemoryCredentials;
}

export function harness<Client extends HostClient = HostClient>(
  credentials: MemoryCredentials = new MemoryCredentials(),
  progressiveArtwork = false,
  createClient?: (options: HostClientOptions) => Client,
  embeddedToken?: string,
): Harness<Client> {
  const clock = new Clock();
  const sockets: FakeSocket[] = [];
  const changes: HostChange[] = [];
  let ids = 0;

  const options: HostClientOptions = {
    url: 'wss://host.test/v1/socket',
    remoteVersion: 'cadenza-web test',
    defaultName: 'Web browser on Mac',
    openSocket: (url) => {
      const socket = new FakeSocket(url);
      sockets.push(socket);

      return socket;
    },
    credentials,
    monotonicNow: () => clock.now,
    schedule: clock.schedule,
    newId: () => {
      ids += 1;

      return `id-${ids}`;
    },
    onChange: (change) => changes.push(change),
    progressiveArtwork,
  };

  if (embeddedToken !== undefined) options.embeddedToken = embeddedToken;

  // SAFETY: Client is HostClient unless the caller passes createClient, and only a caller that names a subclass passes it.
  return {
    client: createClient
      ? createClient(options)
      : (new HostClient(options) as Client),
    sockets,
    changes,
    clock,
    credentials,
  };
}

export function welcome(
  issuedToken: string | null,
  capabilities: string[] = ['artwork.host-cache'],
  lan: { address: string; port: number; name?: string | null } | null = null,
): JsonObject {
  const fields: JsonObject = {
    host_id: remoteId,
    host_name: 'Living room Mac',
    host_epoch: epoch,
    remote_id: remoteId,
    token: issuedToken,
    host_time_ms: hostOffsetMs,
    capabilities,
  };

  if (lan !== null) {
    fields.host_address = lan.address;
    fields.web_port = lan.port;
  }

  if (lan?.name) fields.web_host = lan.name;

  return { type: 'welcome', welcome: fields };
}

// Answers each clock probe as the Host would: 10 ms round trip, Host clock 1000 ms ahead. A reply triggers the next
// probe, so the loop continues until no unanswered probe remains.
export function answerClockProbes(
  socket: FakeSocket,
  clock: Clock,
  roundTripMs = 10,
): void {
  const answered = new Set<JsonValue | undefined>();

  for (;;) {
    const frame = socket
      .framesOfType('clock')
      .find((candidate) => !answered.has(candidate.request_id));

    if (frame === undefined) return;
    answered.add(frame.request_id);
    const sample = objectField(frame, 'clock');

    const sentAtRemote =
      sample === null ? null : counterField(sample, 'sent_at_remote_ms');

    if (sentAtRemote === null) return;
    clock.advance(roundTripMs);
    const hostAt = sentAtRemote + hostOffsetMs + roundTripMs / 2;
    socket.receive({
      type: 'clock',
      request_id: frame.request_id ?? null,
      clock: {
        sent_at_remote_ms: sentAtRemote,
        received_at_host_ms: hostAt,
        sent_at_host_ms: hostAt,
      },
    });
  }
}

export function snapshotFrame(
  revision: number,
  hostBudget: string | null = null,
): JsonObject {
  return {
    type: 'state',
    snapshot: {
      host_id: remoteId,
      host_epoch: epoch,
      revision,
      sequence: 1,
      host_time_ms: 2_000,
      allow_cross_remote_edits: false,
      playing: true,
      volume: 50,
      shuffle: false,
      repeat: 'off',
      current: null,
      queue: [],
      quality: 'unknown',
      synchronized: true,
      observation_gap: false,
      host_budget: hostBudget,
    },
  };
}

// A state frame with a song playing, so commands for that song's occurrence can be sent.
export function playingSnapshotFrame(
  revision: number,
  playingOccurrenceId: string = occurrenceId,
  playing = true,
): JsonObject {
  const frame = snapshotFrame(revision);
  const snapshot = objectField(frame, 'snapshot');

  return {
    ...frame,
    snapshot: {
      ...snapshot,
      playing,
      current: {
        occurrence_id: playingOccurrenceId,
        requester_name: 'Mia',
        song: {
          source: 'catalog',
          id: '1440857781',
          title: 'Breathe Deeper',
          artist: 'Tame Impala',
          album: 'The Slow Rush',
          duration_ms: 372_000,
          artwork_url: 'https://example.com/art.jpg',
        },
        position_ms: 1_000,
        sampled_at_host_ms: 2_000,
      },
    },
  };
}

export function phases(changes: HostChange[]): string[] {
  return changes.flatMap((change) =>
    change.kind === 'phase' ? [change.phase] : [],
  );
}

export function results(changes: HostChange[]): CommandResult[] {
  return changes.flatMap((change) =>
    change.kind === 'commandResolved' ? [change.result] : [],
  );
}
