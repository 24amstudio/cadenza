import type { ArtworkMode, HostChange } from './clientTypes';

export function unservedArtworkChange(
  artworkUrl: string,
  mode: ArtworkMode,
): HostChange {
  return mode.kind === 'motion'
    ? {
        kind: 'motion',
        artworkUrl,
        video: null,
        unavailable: true,
        requestId: null,
      }
    : {
        kind: 'artwork',
        artworkUrl,
        dataUrl: null,
        full: true,
        requestId: null,
      };
}
