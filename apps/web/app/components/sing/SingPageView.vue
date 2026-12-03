<script setup lang="ts">
import {
  computed,
  nextTick,
  onBeforeUnmount,
  onMounted,
  ref,
  watch,
} from 'vue';
import type { LyricDocument } from '~/lib/protocol/types';
import {
  activeLineIndices,
  lyricsLevel,
  sweepEdgeWidth,
  wordFills,
} from '~/lib/lyrics';
import {
  nextSingLine,
  singPageClockMs,
  type SingPageState,
} from '~/lib/sing/singPage';
import { connectSingPage } from '~/lib/sing/singPageSocket';

interface ReceivedState {
  state: SingPageState;
  receivedAtMs: number;
}

const token =
  typeof window === 'undefined'
    ? ''
    : (new URLSearchParams(window.location.search).get('token') ?? '');

const received = ref<ReceivedState | null>(null);
const lyrics = ref<LyricDocument | null>(null);
const connected = ref(false);
const now = ref(0);
const lyricStage = ref<HTMLElement | null>(null);
const following = ref(true);
let frameId = 0;
let disconnect: (() => void) | null = null;
let lyricResizeObserver: ResizeObserver | null = null;

const matchingLyrics = computed<LyricDocument | null>(() => {
  const document = lyrics.value;
  const state = received.value?.state;

  return document !== null &&
    state !== undefined &&
    document.occurrenceId === state.occurrenceId
    ? document
    : null;
});

const level = computed(() => lyricsLevel(matchingLyrics.value));

const clockMs = computed(() => {
  const current = received.value;

  return current === null
    ? 0
    : singPageClockMs(current.state, current.receivedAtMs, now.value);
});

const activeIndices = computed(() => {
  const document = matchingLyrics.value;

  return document !== null && level.value >= 2
    ? activeLineIndices(document.lines, clockMs.value)
    : [];
});

const currentIndex = computed(() => activeIndices.value.at(-1) ?? -1);

const upcoming = computed(() => {
  const document = matchingLyrics.value;

  return document !== null && level.value >= 2
    ? nextSingLine(document.lines, clockMs.value)
    : null;
});

const upcomingIndex = computed(() => {
  const lines = matchingLyrics.value?.lines ?? [];

  return upcoming.value === null
    ? -1
    : lines.findIndex((line) => line.id === upcoming.value?.id);
});

const timedContextLines = 3;

const visibleTimedLines = computed(() => {
  const lines = matchingLyrics.value?.lines ?? [];
  const active = activeIndices.value;
  const firstActive = active[0] ?? upcomingIndex.value;
  const lastActive = active.at(-1) ?? upcomingIndex.value;
  const newestActive = active.at(-1) ?? -1;

  if (firstActive < 0 || lastActive < 0) return [];

  const start = Math.max(0, firstActive - timedContextLines);
  const end = Math.min(lines.length, lastActive + timedContextLines + 1);

  return lines.slice(start, end).map((line, offset) => {
    const index = start + offset;
    const isActive = active.includes(index);

    const distance =
      index < firstActive
        ? firstActive - index
        : index > lastActive
          ? index - lastActive
          : 0;

    return {
      line,
      active: isActive,
      current: index === newestActive,
      next: index === upcomingIndex.value && !isActive,
      distance,
      fills: isActive ? wordFills(line, clockMs.value, true) : [],
    };
  });
});

const untimedLines = computed(() =>
  level.value === 1 ? (matchingLyrics.value?.lines ?? []) : [],
);

const status = computed(() => {
  if (token === '') return 'Open this page from Cadenza Host.';

  if (!connected.value) {
    return received.value === null
      ? 'Connecting to Cadenza Host…'
      : 'Reconnecting to Cadenza Host…';
  }

  if (received.value === null) return 'Waiting for a song.';

  if (matchingLyrics.value !== null && level.value === 0) {
    return 'No lyrics for this song.';
  }

  return '';
});

function scrollToCurrentLines(): void {
  const stage = lyricStage.value;

  if (stage === null) return;

  const currentLines = Array.from(
    stage.querySelectorAll<HTMLElement>('.sing-line--active'),
  );

  const target =
    currentLines.at(-1) ?? stage.querySelector<HTMLElement>('.sing-line--next');

  if (target === null || target === undefined) return;

  const firstRect = (currentLines[0] ?? target).getBoundingClientRect();
  const lastRect = (currentLines.at(-1) ?? target).getBoundingClientRect();
  const stageRect = stage.getBoundingClientRect();
  const center = (firstRect.top + lastRect.bottom) / 2;

  const scrollTop =
    stage.scrollTop + center - stageRect.top - stage.clientHeight / 2;

  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    stage.scrollTop = scrollTop;

    return;
  }

  stage.scrollTo({ top: scrollTop, behavior: 'smooth' });
}

function observeCurrentLines(): void {
  const stage = lyricStage.value;

  if (stage === null || lyricResizeObserver === null) return;

  lyricResizeObserver.disconnect();
  lyricResizeObserver.observe(stage);

  const activeLines = stage.querySelectorAll<HTMLElement>('.sing-line--active');

  const observedLines =
    activeLines.length > 0
      ? activeLines
      : stage.querySelectorAll<HTMLElement>('.sing-line--next');

  observedLines.forEach((line) => lyricResizeObserver?.observe(line));
}

function followCurrentLine(): void {
  following.value = true;
  void nextTick(scrollToCurrentLines);
}

function pauseFollowing(): void {
  following.value = false;
}

function pauseForScrollKey(event: KeyboardEvent): void {
  const scrollKeys = [
    'ArrowDown',
    'ArrowUp',
    'End',
    'Home',
    'PageDown',
    'PageUp',
    ' ',
  ];

  if (scrollKeys.includes(event.key)) pauseFollowing();
}

function pauseForScrollbarPointer(event: PointerEvent): void {
  if (event.target === lyricStage.value) pauseFollowing();
}

watch(
  () => matchingLyrics.value?.occurrenceId,
  () => {
    following.value = true;
  },
);

watch([currentIndex, upcomingIndex], async () => {
  await nextTick();
  observeCurrentLines();

  if (following.value) scrollToCurrentLines();
});

function tick(): void {
  if (received.value?.state.playing) now.value = performance.now();
  frameId = requestAnimationFrame(tick);
}

onMounted(() => {
  frameId = requestAnimationFrame(tick);
  lyricResizeObserver = new ResizeObserver(() => {
    if (following.value) void nextTick(scrollToCurrentLines);
  });
  observeCurrentLines();

  if (token === '') return;

  const scheme = window.location.protocol === 'https:' ? 'wss' : 'ws';

  disconnect = connectSingPage(
    `${scheme}://${window.location.host}/sing/live?token=${encodeURIComponent(token)}`,
    {
      onState: (state, receivedAtMs) => {
        received.value = { state, receivedAtMs };
        now.value = receivedAtMs;
      },
      onLyrics: (document) => {
        lyrics.value = document;
      },
      onConnection: (value) => {
        connected.value = value;
      },
    },
  );
});

onBeforeUnmount(() => {
  cancelAnimationFrame(frameId);
  lyricResizeObserver?.disconnect();
  disconnect?.();
});
</script>

<template>
  <main class="sing" aria-label="Theatre lyrics">
    <header class="sing-head">
      <template v-if="received !== null">
        <h1 class="sing-song">{{ received.state.title }}</h1>
        <p class="sing-artist">{{ received.state.artist }}</p>
      </template>
    </header>

    <div class="sing-stage-wrap">
      <section
        v-if="level >= 2"
        ref="lyricStage"
        class="sing-stage sing-stage--timed"
        aria-label="Lyrics"
        tabindex="0"
        @wheel="pauseFollowing"
        @touchmove.passive="pauseFollowing"
        @keydown="pauseForScrollKey"
        @pointerdown="pauseForScrollbarPointer"
      >
        <div
          v-for="entry in visibleTimedLines"
          :key="entry.line.id"
          class="sing-line"
          :class="{
            'sing-line--active': entry.active,
            'sing-line--near': !entry.active && entry.distance === 1,
            'sing-line--far': !entry.active && entry.distance > 1,
            'sing-line--next': entry.next,
          }"
          :aria-current="entry.current ? 'true' : undefined"
        >
          <template v-if="entry.active && entry.line.words.length > 0">
            <span
              v-for="(word, wordIndex) in entry.line.words"
              :key="wordIndex"
              class="sing-word"
              :style="{
                '--fill': `${entry.fills[wordIndex] ?? 0}%`,
                '--soft': `${sweepEdgeWidth(entry.fills[wordIndex] ?? 0)}%`,
              }"
              >{{ word.text }}</span
            >
          </template>
          <template v-else>{{ entry.line.text }}</template>
          <p
            v-if="entry.active && entry.line.translation"
            class="sing-translation"
          >
            {{ entry.line.translation }}
          </p>
        </div>
      </section>

      <section
        v-else-if="level === 1"
        ref="lyricStage"
        class="sing-stage sing-stage--untimed"
        aria-label="Lyrics"
        tabindex="0"
      >
        <p v-for="(line, index) in untimedLines" :key="index" class="sing-line">
          {{ line.text }}
        </p>
      </section>

      <div v-else class="sing-stage" />

      <button
        v-if="level >= 2 && !following"
        class="sing-follow"
        type="button"
        @click="followCurrentLine"
      >
        Follow current line
      </button>
    </div>

    <p v-if="status !== ''" class="sing-status" role="status">
      {{ status }}
    </p>
  </main>
</template>

<style scoped>
.sing {
  position: fixed;
  inset: 0;
  box-sizing: border-box;
  display: grid;
  grid-template-rows: auto minmax(0, 1fr) auto;
  gap: clamp(12px, 2vh, 24px);
  padding-block-start: max(clamp(12px, 2.6vh, 36px), env(safe-area-inset-top));
  padding-block-end: max(clamp(12px, 2.6vh, 36px), env(safe-area-inset-bottom));
  padding-inline-start: max(
    clamp(16px, 3.4vw, 56px),
    env(safe-area-inset-left)
  );
  padding-inline-end: max(clamp(16px, 3.4vw, 56px), env(safe-area-inset-right));
  --sing-ease: cubic-bezier(0.2, 0.7, 0.2, 1);
  animation: sing-enter 600ms var(--sing-ease) both;
  background:
    linear-gradient(
      120deg,
      rgb(0 0 0 / 0.38),
      rgb(0 0 0 / 0.18) 48%,
      rgb(0 0 0 / 0.44)
    ),
    radial-gradient(ellipse at 14% 38%, rgb(135 42 20 / 0.78), transparent 43%),
    radial-gradient(ellipse at 86% 20%, rgb(113 59 25 / 0.6), transparent 48%),
    radial-gradient(ellipse at 72% 92%, rgb(131 95 47 / 0.48), transparent 42%),
    linear-gradient(130deg, #170908, #24120e 48%, #211a12);
  color: #f5f5f5;
  overflow: hidden;
}

.sing-head {
  min-width: 0;
  max-width: min(64ch, 100%);
}

.sing-stage-wrap {
  position: relative;
  min-height: 0;
}

.sing-song {
  margin: 0;
  font-size: clamp(1.1rem, 0.9rem + 1vw, 1.75rem);
  font-weight: 700;
  line-height: 1.15;
  overflow-wrap: anywhere;
  text-wrap: balance;
}

.sing-artist {
  margin: 0;
  color: rgb(255 255 255 / 0.72);
  font-size: clamp(0.95rem, 0.75rem + 0.65vw, 1.25rem);
  line-height: 1.35;
  overflow-wrap: anywhere;
}

.sing-stage {
  min-height: 0;
  height: 100%;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: safe center;
  gap: clamp(0.9rem, 2.6vh, 1.75rem);
  overflow: auto;
  overscroll-behavior-y: contain;
  text-align: center;
}

.sing-line {
  margin: 0;
  width: min(100%, 44ch);
  font-size: clamp(1.75rem, 1rem + 4.2vh, 4.6rem);
  font-weight: 700;
  line-height: 1.18;
  text-wrap: balance;
  overflow-wrap: anywhere;
  transform-origin: center;
  transition:
    transform 520ms var(--sing-ease),
    opacity 420ms ease,
    filter 420ms ease,
    color 420ms ease;
}

.sing-line--active {
  color: #fff;
  text-shadow: 0 2px 32px rgb(0 0 0 / 0.36);
  transform: scale(1);
  animation: sing-line-enter 480ms var(--sing-ease) both;
}

.sing-line--near {
  opacity: 0.78;
  font-weight: 600;
  filter: blur(0.3px);
  transform: scale(0.97);
}

.sing-line--far {
  opacity: 0.56;
  font-weight: 600;
  filter: blur(0.6px);
  transform: scale(0.94);
}

.sing-line--next {
  opacity: 0.7;
  font-size: clamp(1.25rem, 0.9rem + 2.4vh, 2.6rem);
  font-weight: 600;
  filter: blur(0.3px);
}

.sing-word {
  background-image: linear-gradient(
    90deg,
    #fff max(0%, calc(var(--fill) - var(--soft, 0%))),
    rgb(255 255 255 / 0.38) min(100%, calc(var(--fill) + var(--soft, 0%)))
  );
  -webkit-background-clip: text;
  background-clip: text;
  color: transparent;
  -webkit-box-decoration-break: clone;
  box-decoration-break: clone;
}

.sing-translation {
  margin: 0.25em 0 0;
  color: rgb(255 255 255 / 0.76);
  font-size: clamp(1rem, 0.8rem + 1.2vw, 1.75rem);
  font-weight: 500;
  line-height: 1.4;
  overflow-wrap: anywhere;
}

.sing-status {
  margin: 0;
  color: rgb(255 255 255 / 0.72);
  font-size: clamp(0.95rem, 0.85rem + 0.4vw, 1.1rem);
  line-height: 1.4;
  text-align: center;
}

.sing-stage:focus {
  outline: none;
}

.sing-stage:focus-visible {
  outline: 2px solid rgb(255 255 255 / 0.8);
  outline-offset: 4px;
  border-radius: 16px;
}

.sing-stage--untimed {
  align-items: stretch;
  justify-content: flex-start;
  gap: 1.25rem;
  padding-block: 1.5rem;
}

.sing-stage--untimed .sing-line {
  margin-inline: auto;
  color: rgb(255 255 255 / 0.8);
  font-size: clamp(1.125rem, 1rem + 0.8vw, 1.625rem);
  font-weight: 500;
  line-height: 1.5;
  text-align: start;
  text-wrap: pretty;
}

.sing-follow {
  position: absolute;
  z-index: 1;
  inset-block-end: 12px;
  inset-inline-start: 50%;
  transform: translateX(-50%);
  min-block-size: 44px;
  padding: 9px 18px;
  border: 1px solid rgb(255 255 255 / 0.2);
  border-radius: 999px;
  background: rgb(34 22 17 / 0.86);
  color: #fff;
  font: inherit;
  font-size: 0.875rem;
  font-weight: 650;
  white-space: nowrap;
  box-shadow: 0 8px 24px rgb(0 0 0 / 0.38);
  backdrop-filter: blur(20px);
  cursor: pointer;
}

.sing-follow:hover {
  background: rgb(54 36 28 / 0.92);
}

.sing-follow:focus-visible {
  outline: 2px solid rgb(255 255 255 / 0.86);
  outline-offset: 3px;
}

@media (max-width: 600px) {
  .sing-stage--timed {
    gap: 0.75rem;
  }

  .sing-line {
    font-size: clamp(1.35rem, 0.95rem + 4vw, 3.25rem);
  }
}

@media (prefers-reduced-motion: reduce) {
  .sing,
  .sing-line,
  .sing-line--active {
    animation: none;
    transition: none;
  }
}

@keyframes sing-enter {
  from {
    opacity: 0;
  }
}

@keyframes sing-line-enter {
  from {
    opacity: 0.35;
    transform: translateY(0.5em) scale(0.97);
  }
}
</style>
