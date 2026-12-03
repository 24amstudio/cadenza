import { HostClient, type HostChange, type HostPhase } from './client';
import { openBrowserSocket } from './browserSocket';
import { createCredentialStore } from './credentials';
import { browserStorage } from './browserStorage';
import { defaultRemoteName, remoteVersion, socketUrlFor } from './endpoint';
import { randomUuid } from './ids';
import { LanFirstHostClient } from './lanFirstClient';
import { readInvitationSecret } from './pairing';
import { scheduleTask } from './scheduleTask';
import { currentTasteDigest } from '~/lib/tasteDigestSource';
import {
  readEmbeddedHostSession,
  type EmbeddedHostSession,
} from './embeddedSession';

interface StartHostClientOptions {
  embeddedSession: EmbeddedHostSession | null;
  bluetoothSupported: boolean;
  onBluetoothUnavailable: () => void;
  onChange: (change: HostChange) => void;
}

interface StartedHostClient {
  client: HostClient;
  remoteName: string;
  embedded: boolean;
}

// A stored pairing or an embedded Host session starts in the connecting state, so the first render never shows the
// pairing view.
export function initialHostPhase(): HostPhase {
  const connecting =
    readEmbeddedHostSession() !== null ||
    createCredentialStore(browserStorage()).read() !== null;

  return connecting ? 'connecting' : 'unpaired';
}

export function startHostClient(
  options: StartHostClientOptions,
): StartedHostClient {
  if (options.embeddedSession !== null) {
    const client = new HostClient({
      url: `ws://127.0.0.1:${window.location.port}/v1/socket`,
      remoteVersion,
      defaultName: 'Cadenza Host',
      embeddedToken: options.embeddedSession.token,
      openSocket: openBrowserSocket,
      credentials: createCredentialStore(null),
      monotonicNow: () => performance.now(),
      schedule: scheduleTask,
      newId: randomUuid,
      onChange: options.onChange,
    });

    client.start(null);

    return { client, remoteName: 'Cadenza Host', embedded: true };
  }

  const secret = readInvitationSecret(window.location.hash);

  if (secret !== null) {
    window.history.replaceState(
      null,
      '',
      window.location.pathname + window.location.search,
    );
  }

  const client = new LanFirstHostClient({
    url: socketUrlFor(window.location.href),
    remoteVersion,
    defaultName: defaultRemoteName(navigator.userAgent),
    openSocket: openBrowserSocket,
    progressiveArtwork: options.bluetoothSupported,
    tasteDigest: currentTasteDigest,
    credentials: createCredentialStore(browserStorage()),
    monotonicNow: () => performance.now(),
    schedule: scheduleTask,
    newId: randomUuid,
    onChange: options.onChange,
  });

  if (options.bluetoothSupported) {
    if (!client.connectOverLan(options.onBluetoothUnavailable)) {
      options.onBluetoothUnavailable();
    }
  } else {
    client.start(secret);
  }

  return { client, remoteName: client.remoteName(), embedded: false };
}
