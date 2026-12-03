export interface EmbeddedHostSession {
  mode: 'host';
  token: string;
  version: string;
}

export interface TheatreBridgeMessage {
  action: string;
}

interface TheatreBridge {
  postMessage: (message: TheatreBridgeMessage) => void;
}

declare global {
  interface Window {
    __CADENZA_HOST_EMBED__?: EmbeddedHostSession;
    webkit?: {
      messageHandlers?: Record<string, TheatreBridge>;
    };
  }
}

export const THEATRE_ACTION = 'theatre.open';

// Asks the Host's Mac to open Theatre mode. Only the Music workspace WebView has the handler, so this returns false in a
// browser.
export function openTheatre(): boolean {
  const handler = window.webkit?.messageHandlers?.cadenzaHost;

  if (handler === undefined) return false;

  handler.postMessage({ action: THEATRE_ACTION });

  return true;
}

export function readEmbeddedHostSession(): EmbeddedHostSession | null {
  if (typeof window === 'undefined') return null;

  const session = window.__CADENZA_HOST_EMBED__;

  return session?.mode === 'host' ? session : null;
}
