import { afterEach, describe, expect, test } from 'bun:test';
import {
  openTheatre,
  THEATRE_ACTION,
  type TheatreBridgeMessage,
} from '../app/lib/host/embeddedSession';

const originalWindow = globalThis.window;

function stubWindow(value: Partial<Window> | undefined): void {
  Object.defineProperty(globalThis, 'window', {
    value,
    configurable: true,
    writable: true,
  });
}

afterEach(() => {
  stubWindow(originalWindow);
});

describe('openTheatre', () => {
  test('asks the Host to open Theatre through the Music workspace bridge', () => {
    const messages: TheatreBridgeMessage[] = [];

    stubWindow({
      webkit: {
        messageHandlers: {
          cadenzaHost: {
            postMessage: (message: TheatreBridgeMessage) => {
              messages.push(message);
            },
          },
        },
      },
    });

    expect(openTheatre()).toBe(true);
    expect(messages).toEqual([{ action: THEATRE_ACTION }]);
  });

  test('does nothing outside the Music workspace', () => {
    stubWindow({});

    expect(openTheatre()).toBe(false);
  });
});
