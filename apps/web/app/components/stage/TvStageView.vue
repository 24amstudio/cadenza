<script setup lang="ts">
import { renderSVG } from 'uqr';
import { useRuntimeConfig } from '#app';
import {
  computed,
  onBeforeUnmount,
  onMounted,
  reactive,
  ref,
  watch,
} from 'vue';
import { activeLineIndices } from '~/lib/lyrics';
import { DRIFT_INTERVAL_MS, driftOffset } from '~/lib/oledDrift';
import { lyricPositionMs } from '~/lib/stage/stageClock';
import { StageController, type StageState } from '~/lib/stage/stageController';

// The 10-foot stage. The TV shows the approved track's artwork, motion loop, and synced lyrics. It takes its keys from a
// TV remote and draws its own pairing prompt until a Host or a paired Remote approves it.

const LIP_SYNC_KEY = 'cadenza.stage.lipSyncMs.v1';
const LIP_SYNC_STEP_MS = 10;
const LIP_SYNC_MAX_MS = 250;
const IDLE_HIDE_MS = 3_000;

type MotionSlot = 'a' | 'b';

const activeIndices = ref<number[]>([]);
const chromeVisible = ref(true);
const driftStep = ref(0);
const lyricsVisible = ref(false);
const progressPositionMs = ref(0);
const lipSyncMs = ref(readLipSync());
const notice = ref<string | null>(null);
const activeMotion = ref<MotionSlot>('a');
const video = ref<HTMLVideoElement | null>(null);
const motionA = ref<HTMLVideoElement | null>(null);
const motionB = ref<HTMLVideoElement | null>(null);

const touch = typeof navigator !== 'undefined' && navigator.maxTouchPoints > 0;

const state = reactive<StageState>({
  phase: 'connecting',
  pin: null,
  pinExpiresAt: null,
  suite: null,
  video: null,
  nextTrackId: null,
  audioUnlocked: false,
  playing: false,
  error: null,
});

let controller: StageController | null = null;
let frameHandle = 0;
let idleTimer: ReturnType<typeof setTimeout> | null = null;
let noticeTimer: ReturnType<typeof setTimeout> | null = null;
let driftTimer: ReturnType<typeof setInterval> | null = null;
let progressUpdatedAt = 0;
let wakeLock: WakeLockSentinel | null = null;

// The motion slot that is loading the next track's loop. It becomes active once its first frame can play.
let loadingMotion: MotionSlot | null = null;

function readLipSync(): number {
  try {
    const value = Number(globalThis.localStorage?.getItem(LIP_SYNC_KEY) ?? 0);

    return Number.isFinite(value)
      ? Math.min(LIP_SYNC_MAX_MS, Math.max(0, value))
      : 0;
  } catch {
    return 0;
  }
}

function saveLipSync(value: number): void {
  try {
    globalThis.localStorage?.setItem(LIP_SYNC_KEY, String(value));
  } catch {
    // The offset applies for this visit only.
  }
}

const lines = computed(() => state.suite?.lines ?? []);
const hasLyrics = computed(() => lines.value.length > 0);

const timedLyrics = computed(() =>
  lines.value.some((line) => line.endMs > line.startMs),
);

const activeLines = computed(() =>
  activeIndices.value.flatMap((index) => {
    const line = lines.value[index];

    return line ? [line] : [];
  }),
);

const previousLine = computed(() => {
  const first = activeIndices.value[0];

  return first === undefined || first === 0
    ? undefined
    : lines.value[first - 1];
});

const followingLine = computed(() => {
  const last = activeIndices.value[activeIndices.value.length - 1];

  return last === undefined ? undefined : lines.value[last + 1];
});

const progress = computed(() => {
  const duration = state.suite?.durationMs ?? 0;

  return duration > 0
    ? Math.min(1, Math.max(0, progressPositionMs.value / duration))
    : 0;
});

const progressLabel = computed(
  () =>
    `${formatTime(progressPositionMs.value)} of ${formatTime(state.suite?.durationMs ?? 0)}`,
);

// The QR code opens this Host's Remote with the PIN, where a paired Remote approves the TV in one tap.
const approvalCode = computed(() => {
  if (state.pin === null || typeof location === 'undefined') return null;

  return renderSVG(`${location.origin}/?stage=${state.pin}`, {
    border: 2,
    ecc: 'M',
  });
});

const pinSeconds = computed(() => {
  if (state.pinExpiresAt === null) return null;

  return Math.max(0, Math.ceil((state.pinExpiresAt - Date.now()) / 1_000));
});

const artwork = computed(() => state.suite?.artworkUrl ?? null);
const motion = computed(() => state.suite?.motionUrl ?? null);
const quality = computed(() => state.suite?.quality ?? null);

const driftStyle = computed(() => {
  const offset = driftOffset(driftStep.value);

  return {
    transform: `translate3d(${offset.x}px, ${offset.y}px, 0)`,
  };
});

function motionElement(slot: MotionSlot): HTMLVideoElement | null {
  return slot === 'a' ? motionA.value : motionB.value;
}

// Motion loops crossfade between two elements. The idle one loads the next clip, and it becomes visible in one frame
// once it can play, so the picture never shows a blank frame between tracks.
watch(motion, (url) => {
  if (!url) return;
  loadingMotion = activeMotion.value === 'a' ? 'b' : 'a';
  const element = motionElement(loadingMotion);

  if (!element) return;
  element.src = url;
  element.load();
});

function onMotionReady(slot: MotionSlot): void {
  if (slot !== loadingMotion) return;
  loadingMotion = null;
  activeMotion.value = slot;
  void motionElement(slot)
    ?.play()
    .catch(() => {});
  motionElement(slot === 'a' ? 'b' : 'a')?.pause();
}

function positionNow(): number {
  if (state.video && video.value && !video.value.paused)
    return video.value.currentTime * 1_000;

  if (!controller || !state.suite) return 0;

  return controller.clock.positionAt(performance.now(), state.suite.durationMs);
}

function frameLoop(): void {
  const position = positionNow();
  const nudge = state.video?.userOffsetMs ?? 0;

  const indices = activeLineIndices(
    lines.value,
    lyricPositionMs(position, lipSyncMs.value, nudge),
  );

  if (indices.join(',') !== activeIndices.value.join(','))
    activeIndices.value = indices;

  if (performance.now() - progressUpdatedAt >= 500) {
    progressPositionMs.value = position;
    progressUpdatedAt = performance.now();
  }

  frameHandle = requestAnimationFrame(frameLoop);
}

function formatTime(milliseconds: number): string {
  const totalSeconds = Math.max(0, Math.floor(milliseconds / 1_000));

  return `${Math.floor(totalSeconds / 60)}:${String(totalSeconds % 60).padStart(2, '0')}`;
}

function wake(): void {
  if (!('wakeLock' in navigator) || wakeLock) return;
  navigator.wakeLock
    .request('screen')
    .then((sentinel) => {
      wakeLock = sentinel;
      sentinel.addEventListener('release', () => (wakeLock = null));
    })
    .catch(() => {});
}

function releaseWake(): void {
  void wakeLock?.release();
  wakeLock = null;
}

watch(
  () => state.playing,
  (playing) => {
    if (playing) wake();
    else releaseWake();
  },
);

function flash(message: string): void {
  notice.value = message;

  if (noticeTimer !== null) clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => (notice.value = null), 1_600);
}

function showChrome(): void {
  chromeVisible.value = true;

  if (idleTimer !== null) clearTimeout(idleTimer);

  if (touch) return;
  idleTimer = setTimeout(() => (chromeVisible.value = false), IDLE_HIDE_MS);
}

function togglePlayback(): void {
  controller?.command(state.playing ? 'playback.pause' : 'playback.resume');
}

function toggleLyrics(): void {
  if (!hasLyrics.value) return;
  lyricsVisible.value = !lyricsVisible.value;
  showChrome();
}

function nudgeLipSync(direction: 1 | -1): void {
  lipSyncMs.value = Math.min(
    LIP_SYNC_MAX_MS,
    Math.max(0, lipSyncMs.value + direction * LIP_SYNC_STEP_MS),
  );
  saveLipSync(lipSyncMs.value);
  flash(`Lip sync ${lipSyncMs.value} ms`);
}

const baseURL = useRuntimeConfig().app.baseURL;

function isNativeKeyTarget(event: KeyboardEvent): boolean {
  const target = event.target;

  if (!(target instanceof HTMLElement)) return false;

  if ((event.key === 'Enter' || event.key === ' ') && target.closest('button'))
    return true;

  if (target.closest('input, textarea, select, [contenteditable="true"]'))
    return true;

  return (
    target.closest('.lyrics-reader') !== null &&
    (event.key === 'ArrowUp' || event.key === 'ArrowDown')
  );
}

function onKey(event: KeyboardEvent): void {
  showChrome();
  void controller?.unlock(baseURL);

  if (isNativeKeyTarget(event)) return;

  if (!handleStageKey(event.key)) return;

  event.preventDefault();
}

function handleStageKey(key: string): boolean {
  switch (key) {
    case 'Enter':
    case ' ':
    case 'MediaPlayPause':
      togglePlayback();

      return true;
    case 'MediaPlay':
      controller?.command('playback.resume');

      return true;
    case 'MediaPause':
      controller?.command('playback.pause');

      return true;
    case 'ArrowRight':
    case 'MediaTrackNext':
      controller?.command('playback.skip');

      return true;
    case 'ArrowLeft':
    case 'MediaTrackPrevious':
      controller?.command('playback.previous');

      return true;
    case 'ArrowUp':
      nudgeLipSync(1);

      return true;
    case 'ArrowDown':
      nudgeLipSync(-1);

      return true;
    case 'l':
    case 'L':
      toggleLyrics();

      return true;
    default:
      return false;
  }
}

function onPointer(): void {
  showChrome();
  void controller?.unlock(baseURL);
}

onMounted(() => {
  controller = new StageController(() => {
    if (controller) Object.assign(state, controller.state);
  });
  Object.assign(state, controller.state);
  controller.start();
  frameHandle = requestAnimationFrame(frameLoop);
  window.addEventListener('keydown', onKey);
  window.addEventListener('pointerdown', onPointer);
  driftTimer = setInterval(() => (driftStep.value += 1), DRIFT_INTERVAL_MS);
  showChrome();
});

watch(
  () => state.suite?.trackId,
  () => {
    lyricsVisible.value = false;
    activeIndices.value = [];
    progressPositionMs.value = 0;
  },
);

onBeforeUnmount(() => {
  cancelAnimationFrame(frameHandle);
  window.removeEventListener('keydown', onKey);
  window.removeEventListener('pointerdown', onPointer);

  if (driftTimer !== null) clearInterval(driftTimer);

  if (idleTimer !== null) clearTimeout(idleTimer);

  if (noticeTimer !== null) clearTimeout(noticeTimer);
  releaseWake();
  controller?.stop();
});
</script>

<template>
  <main
    class="stage"
    :class="{ 'chrome-hidden': !chromeVisible }"
    aria-label="Cadenza TV stage"
  >
    <div class="backdrop" aria-hidden="true">
      <img v-if="artwork" :src="artwork" alt="" class="artwork" />
      <video
        ref="motionA"
        class="motion"
        :class="{ active: activeMotion === 'a' }"
        muted
        loop
        playsinline
        @canplay="onMotionReady('a')"
      />
      <video
        ref="motionB"
        class="motion"
        :class="{ active: activeMotion === 'b' }"
        muted
        loop
        playsinline
        @canplay="onMotionReady('b')"
      />
    </div>

    <video
      v-if="state.video"
      ref="video"
      class="karaoke-video"
      :src="state.video.mediaUrl"
      autoplay
      playsinline
    />

    <section
      v-if="state.phase === 'pairing'"
      class="centered"
      aria-live="polite"
    >
      <p class="title">Approve this TV</p>
      <div
        v-if="approvalCode"
        class="qr"
        aria-hidden="true"
        v-html="approvalCode"
      />
      <p class="pin" aria-label="Pairing PIN">{{ state.pin }}</p>
      <p class="hint">
        Approve it in Cadenza on your host, or from a paired Cadenza Remote, and
        enter this code.
        <span v-if="pinSeconds !== null"
          >The code expires in {{ pinSeconds }} s.</span
        >
      </p>
    </section>

    <section
      v-else-if="state.suite === null"
      class="centered"
      aria-live="polite"
    >
      <p class="title">
        {{
          state.phase === 'offline'
            ? 'Reconnecting to Cadenza'
            : 'Waiting for music'
        }}
      </p>
      <p class="hint">
        {{
          state.phase === 'offline'
            ? 'This TV reconnects automatically when the host is back on the network.'
            : 'Play something on your host to start.'
        }}
      </p>
    </section>

    <section
      v-else
      class="now"
      :class="{ 'no-lyrics': !hasLyrics, 'lyrics-open': lyricsVisible }"
      :style="driftStyle"
    >
      <div class="cover-column">
        <img
          v-if="artwork"
          :src="artwork"
          :alt="`${state.suite.title} album artwork`"
          class="cover"
        />
        <div v-else class="cover-fallback" aria-hidden="true">♫</div>
        <div class="meta">
          <p class="track">{{ state.suite.title }}</p>
          <p class="artist">{{ state.suite.artist }}</p>
          <p v-if="quality" class="badge">{{ quality }}</p>
        </div>
      </div>

      <section
        v-if="hasLyrics"
        class="lyrics-reader"
        aria-label="Lyrics"
        tabindex="0"
      >
        <h2 class="lyrics-heading">Lyrics</h2>
        <div v-if="timedLyrics" class="lyrics-lines">
          <p
            v-if="lyricsVisible && previousLine"
            class="line receding"
            aria-hidden="true"
          >
            {{ previousLine.text }}
          </p>
          <div
            v-if="activeLines.length > 0"
            class="active-lines"
            aria-live="polite"
          >
            <div v-for="line in activeLines" :key="line.id" class="active-line">
              <p
                class="line"
                :class="{
                  end: line.align === 'end',
                  center: line.align === 'center',
                }"
              >
                {{ line.text }}
              </p>
              <p v-if="line.translation" class="translation">
                {{ line.translation }}
              </p>
            </div>
          </div>
          <p v-else class="lyrics-waiting">Lyrics follow the song.</p>
          <p
            v-if="lyricsVisible && followingLine"
            class="line receding"
            aria-hidden="true"
          >
            {{ followingLine.text }}
          </p>
        </div>
        <div v-else class="untimed-lines">
          <p
            v-for="line in lyricsVisible ? lines : lines.slice(0, 2)"
            :key="line.id"
            class="untimed-line"
          >
            {{ line.text }}
          </p>
        </div>
      </section>

      <div class="playback">
        <div
          class="timeline"
          role="progressbar"
          aria-label="Playback position"
          aria-valuemin="0"
          :aria-valuemax="Math.max(1, state.suite.durationMs)"
          :aria-valuenow="progressPositionMs"
          :aria-valuetext="progressLabel"
        >
          <span :style="{ width: `${progress * 100}%` }" />
        </div>
        <div class="time-labels" aria-hidden="true">
          <span>{{ formatTime(progressPositionMs) }}</span>
          <span>{{ formatTime(state.suite.durationMs) }}</span>
        </div>
        <nav class="transport" aria-label="Playback controls">
          <button
            type="button"
            @click="controller?.command('playback.previous')"
          >
            Previous
          </button>
          <button type="button" @click="togglePlayback">
            {{ state.playing ? 'Pause' : 'Play' }}
          </button>
          <button type="button" @click="controller?.command('playback.skip')">
            Next
          </button>
          <button
            v-if="hasLyrics"
            type="button"
            :aria-pressed="lyricsVisible"
            @click="toggleLyrics"
          >
            Lyrics
          </button>
        </nav>
      </div>
    </section>

    <div v-if="notice" class="notice" role="status">{{ notice }}</div>
    <div v-if="state.error" class="notice error" role="alert">
      {{ state.error }}
    </div>
  </main>
</template>

<style scoped>
.stage {
  position: fixed;
  inset: 0;
  overflow: hidden;
  background: #000;
  color: #f5f5f7;
  font-family: var(--font-display, system-ui), system-ui, sans-serif;
}

.stage.chrome-hidden {
  cursor: none;
}

.backdrop,
.motion,
.artwork,
.karaoke-video {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
}

.backdrop::after {
  position: absolute;
  inset: 0;
  background: linear-gradient(
    100deg,
    rgb(0 0 0 / 0.82),
    rgb(0 0 0 / 0.46) 58%,
    rgb(0 0 0 / 0.7)
  );
  content: '';
}

.artwork,
.motion {
  object-fit: cover;
}

.artwork {
  filter: blur(40px) brightness(0.45);
  transform: scale(1.12);
}

.motion {
  opacity: 0;
}

.motion.active {
  opacity: 0.55;
}

.karaoke-video {
  object-fit: contain;
  background: #000;
}

.centered {
  position: absolute;
  inset: 0;
  display: grid;
  place-content: center;
  justify-items: center;
  gap: 1.25rem;
  text-align: center;
  padding: 0 16px;
}

.qr {
  width: clamp(160px, 22vh, 260px);
  height: clamp(160px, 22vh, 260px);
  border-radius: 16px;
  background: #fff;
  overflow: hidden;
}

.qr :deep(svg) {
  display: block;
  width: 100%;
  height: 100%;
}

.pin {
  font-size: clamp(5rem, 14vw, 11rem);
  font-weight: 700;
  letter-spacing: 0.12em;
  font-variant-numeric: tabular-nums;
  margin: 0;
}

.title {
  font-size: clamp(2rem, 4vw, 3.25rem);
  font-weight: 650;
  margin: 0;
}

.hint {
  color: rgb(245 245 247 / 0.7);
  font-size: clamp(1rem, 1.6vw, 1.5rem);
  max-width: 34ch;
  margin: 0;
}

.now {
  position: absolute;
  inset: clamp(24px, 5vw, 80px);
  display: grid;
  grid-template-columns: minmax(0, 0.92fr) minmax(0, 1.08fr);
  align-items: center;
  gap: clamp(2rem, 6vw, 7rem);
  transition: transform 0.6s var(--ease-standard, ease);
}

.now.no-lyrics {
  grid-template-columns: minmax(0, 1fr);
}

.cover-column {
  display: grid;
  align-content: center;
  gap: clamp(1rem, 2.2vh, 2rem);
  min-width: 0;
}

.now.no-lyrics .cover-column {
  grid-template-columns: minmax(0, min(46vh, 38vw)) minmax(0, 1fr);
  align-items: center;
}

.cover,
.cover-fallback {
  width: min(100%, 50vh);
  max-height: 50vh;
  aspect-ratio: 1;
  border-radius: clamp(1rem, 2vw, 2rem);
  box-shadow: 0 1.5rem 4rem rgb(0 0 0 / 0.35);
  object-fit: cover;
}

.cover-fallback {
  display: grid;
  place-items: center;
  background: rgb(255 255 255 / 0.12);
  color: rgb(255 255 255 / 0.85);
  font-size: clamp(4rem, 10vw, 10rem);
}

.meta {
  display: grid;
  gap: 0.4rem;
  min-width: 0;
}

.track {
  overflow-wrap: break-word;
  font-size: clamp(1.8rem, 3.3vw, 3rem);
  font-weight: 700;
  line-height: 1.12;
  margin: 0;
}

.artist {
  color: rgb(255 255 255 / 0.86);
  font-size: clamp(1.2rem, 1.8vw, 1.8rem);
  margin: 0;
}

.badge {
  justify-self: start;
  margin: 0.25rem 0 0;
  padding: 0.35rem 0.85rem;
  border-radius: 999px;
  background: rgb(255 255 255 / 0.18);
  font-size: clamp(0.9rem, 1.2vw, 1.15rem);
}

.lyrics-reader {
  display: grid;
  align-content: center;
  gap: clamp(1rem, 3vh, 2.5rem);
  max-height: 60vh;
  min-width: 0;
  overflow-y: auto;
  padding: 0.5rem;
  outline: none;
  scrollbar-width: thin;
}

.lyrics-reader:focus-visible {
  outline: 3px solid rgb(255 255 255 / 0.85);
  outline-offset: 0.5rem;
  border-radius: 1rem;
}

.lyrics-heading {
  margin: 0;
  font-size: clamp(1.1rem, 1.4vw, 1.45rem);
  font-weight: 600;
}

.lyrics-lines,
.active-lines,
.active-line {
  display: grid;
  gap: clamp(0.5rem, 1.5vh, 1.25rem);
}

.line {
  margin: 0;
  font-size: clamp(2.2rem, 5vw, 5.25rem);
  font-weight: 720;
  line-height: 1.12;
  overflow-wrap: break-word;
  text-shadow: 0 2px 22px rgb(0 0 0 / 0.6);
}

.line.end {
  text-align: right;
}

.line.center {
  text-align: center;
}

.translation {
  margin: 0;
  color: rgb(255 255 255 / 0.9);
  font-size: clamp(1.3rem, 2.4vw, 2.25rem);
  line-height: 1.3;
  text-shadow: 0 2px 18px rgb(0 0 0 / 0.65);
}

.receding {
  color: rgb(255 255 255 / 0.58);
  font-size: clamp(1.5rem, 2.4vw, 2.4rem);
  font-weight: 560;
}

.lyrics-waiting {
  max-width: 28ch;
  margin: 0;
  color: rgb(255 255 255 / 0.82);
  font-size: clamp(1.75rem, 3.4vw, 3.4rem);
  line-height: 1.2;
}

.untimed-lines {
  display: grid;
  gap: 1.1rem;
}

.untimed-line {
  margin: 0;
  color: rgb(255 255 255 / 0.92);
  font-size: clamp(1.5rem, 2.8vw, 2.8rem);
  line-height: 1.25;
}

.playback {
  position: absolute;
  right: 0;
  bottom: 0;
  display: grid;
  gap: 0.8rem;
  width: min(100%, 42rem);
}

.timeline {
  position: relative;
  height: 0.45rem;
  overflow: hidden;
  border-radius: 999px;
  background: rgb(255 255 255 / 0.48);
}

.timeline span {
  display: block;
  height: 100%;
  border-radius: inherit;
  background: #fff;
}

.time-labels {
  display: flex;
  justify-content: space-between;
  color: rgb(255 255 255 / 0.82);
  font-size: clamp(1rem, 1.3vw, 1.25rem);
  font-variant-numeric: tabular-nums;
}

.notice {
  position: absolute;
  top: 24px;
  right: 24px;
  padding: 0.6rem 1rem;
  border-radius: 12px;
  background: rgb(20 20 24 / 0.8);
  font-size: 1rem;
}

.notice.error {
  color: #ff8a8a;
}

.transport {
  display: flex;
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 0.75rem;
}

.transport button {
  min-width: 6rem;
  min-height: 3.5rem;
  padding: 0.75rem 1.1rem;
  border: 1px solid rgb(255 255 255 / 0.28);
  border-radius: 999px;
  background: rgb(12 12 14 / 0.5);
  color: inherit;
  font: inherit;
  font-size: clamp(1.15rem, 1.55vw, 1.4rem);
  cursor: pointer;
}

.transport button:hover,
.transport button[aria-pressed='true'] {
  background: rgb(255 255 255 / 0.22);
}

.transport button:focus-visible {
  outline: 3px solid #fff;
  outline-offset: 3px;
}

@media (max-width: 760px) {
  .now {
    inset: 24px 20px 166px;
    grid-template-columns: minmax(0, 1fr);
    grid-template-rows: auto minmax(0, 1fr);
    align-content: center;
    gap: 1.25rem;
    overflow-y: auto;
  }

  .cover-column {
    grid-template-columns: minmax(96px, 28vw) minmax(0, 1fr);
    align-items: center;
    gap: 1rem;
  }

  .now.no-lyrics .cover-column {
    grid-template-columns: minmax(96px, 28vw) minmax(0, 1fr);
  }

  .cover,
  .cover-fallback {
    width: 100%;
    max-height: 28vw;
    border-radius: 1rem;
  }

  .lyrics-reader {
    align-self: start;
    min-height: 0;
    max-height: min(36vh, 18rem);
    align-content: start;
  }

  .receding {
    display: none;
  }

  .playback {
    right: 20px;
    bottom: 16px;
    left: 20px;
    width: auto;
  }

  .transport {
    justify-content: center;
    gap: 0.5rem;
  }

  .transport button {
    min-width: 4.5rem;
    min-height: 3rem;
    padding: 0.5rem 0.65rem;
    font-size: 0.95rem;
  }
}

@media (prefers-reduced-motion: reduce) {
  .now {
    transition: none;
  }
}
</style>
