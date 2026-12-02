import { artworkDataUrl } from './artwork';
import type { HostChange, PendingRequest } from './clientTypes';
import type { HostMessage } from '../protocol/decode';

type ArtworkRequest = Extract<PendingRequest, { kind: 'artwork' }>;

export class ArtworkResponses {
  private readonly requests: Map<string, PendingRequest>;
  private readonly emit: (change: HostChange) => void;

  constructor(
    requests: Map<string, PendingRequest>,
    emit: (change: HostChange) => void,
  ) {
    this.requests = requests;
    this.emit = emit;
  }

  receive(message: Extract<HostMessage, { type: 'artwork' }>): void {
    const dataUrl = artworkDataUrl(message.dataBase64);

    if (message.variant === 'preview') {
      this.preview(message.artworkUrl, dataUrl, message.requestId);
    } else {
      this.full(message.artworkUrl, dataUrl, message.requestId);
    }
  }

  // The preview is shown at once. The request stays open, because the full image follows on it.
  preview(artworkUrl: string, dataUrl: string | null, requestId: string): void {
    const request = this.requests.get(requestId);

    if (request?.kind !== 'artwork') return;
    // A preview-only request is answered by its preview.

    if (request.lane === 'preview') this.requests.delete(requestId);
    this.emit({
      kind: 'artwork',
      artworkUrl,
      dataUrl,
      full: false,
      requestId,
    });
  }

  full(artworkUrl: string, dataUrl: string | null, requestId: string): void {
    this.requests.delete(requestId);
    this.emit({
      kind: 'artwork',
      artworkUrl,
      dataUrl,
      full: true,
      requestId,
    });
  }

  // The Host refused the request or it failed. A motion request fails as a refusal, which means the song has none.
  failed(request: ArtworkRequest, requestId: string): void {
    if (request.lane === 'motion') {
      this.emit({
        kind: 'motion',
        artworkUrl: request.artworkUrl,
        video: null,
        unavailable: true,
        requestId,
      });

      return;
    }

    this.full(request.artworkUrl, null, requestId);
  }

  motionUnavailable(requestId: string): void {
    const request = this.requests.get(requestId);

    if (request?.kind !== 'artwork' || request.lane !== 'motion') return;
    this.requests.delete(requestId);
    this.failed(request, requestId);
  }
}
