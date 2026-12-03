export interface EmbeddedHostSession {
  mode: 'host';
  token: string;
  version: string;
}

declare global {
  interface Window {
    __CADENZA_HOST_EMBED__?: EmbeddedHostSession;
  }
}

export function readEmbeddedHostSession(): EmbeddedHostSession | null {
  if (typeof window === 'undefined') return null;

  const session = window.__CADENZA_HOST_EMBED__;

  return session?.mode === 'host' ? session : null;
}
