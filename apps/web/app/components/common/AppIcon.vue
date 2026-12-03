<script setup lang="ts">
import { computed } from 'vue';

export type IconName =
  | 'play'
  | 'pause'
  | 'previous'
  | 'next'
  | 'lyrics'
  | 'queue'
  | 'now'
  | 'settings'
  | 'speaker'
  | 'speaker-muted'
  | 'output'
  | 'refresh'
  | 'qr'
  | 'host'
  | 'check'
  | 'fullscreen'
  | 'collapse'
  | 'search'
  | 'library'
  | 'heart'
  | 'heart-filled'
  | 'shuffle'
  | 'repeat'
  | 'repeat-one'
  | 'back'
  | 'close'
  | 'bluetooth'
  | 'wifi'
  | 'ambient'
  | 'playlist-add'
  | 'theatre'
  | 'microphone';

// Paths are drawn on a 24-unit grid. Transport glyphs are solid; everything else is a 1.8-unit outline.
const iconPaths: Record<IconName, string[]> = {
  play: [
    'M8 5.6v12.8c0 .8.9 1.3 1.6.9l10.2-6.4c.6-.4.6-1.3 0-1.7L9.6 4.7C8.9 4.3 8 4.8 8 5.6Z',
  ],
  pause: ['M7 5.5h3.5v13H7zM13.5 5.5H17v13h-3.5z'],
  previous: [
    'M6 5.5h2.2v13H6zM18.8 6.2v11.6c0 .8-.9 1.3-1.6.9l-8.9-5.8a1 1 0 0 1 0-1.8l8.9-5.8c.7-.4 1.6.1 1.6.9Z',
  ],
  next: [
    'M16 5.5h2.2v13H16zM5.2 6.2v11.6c0 .8.9 1.3 1.6.9l8.9-5.8a1 1 0 0 0 0-1.8L6.8 5.3c-.7-.4-1.6.1-1.6.9Z',
  ],
  lyrics: ['M4.5 5.5h15v10h-8.2l-3.8 3v-3h-3Z', 'M8 9.5h8', 'M8 12.5h5'],
  queue: [
    'M4 6.5h9',
    'M4 11.5h9',
    'M4 16.5h5',
    'M16.5 14.2v-4.4a.6.6 0 0 1 .9-.5l3.6 2.2a.6.6 0 0 1 0 1l-3.6 2.2a.6.6 0 0 1-.9-.5Z',
  ],
  now: [
    'M9 17.5V6.2l10-2v11.3',
    'M9 17.5a2.5 2.5 0 1 1-5 0a2.5 2.5 0 1 1 5 0',
    'M19 15.5a2.5 2.5 0 1 1-5 0a2.5 2.5 0 1 1 5 0',
  ],
  settings: [
    'M4 7h9',
    'M17 7h3',
    'M4 17h3',
    'M11 17h9',
    'M15 7a2 2 0 1 1-4 0a2 2 0 1 1 4 0Z',
    'M9 17a2 2 0 1 1-4 0a2 2 0 1 1 4 0Z',
  ],
  speaker: [
    'M4 9.5h3.2L12 6v12l-4.8-3.5H4Z',
    'M15.5 9.2a4 4 0 0 1 0 5.6',
    'M18.2 6.6a7.8 7.8 0 0 1 0 10.8',
  ],
  'speaker-muted': [
    'M4 9.5h3.2L12 6v12l-4.8-3.5H4Z',
    'M16 9.8l4.4 4.4',
    'M20.4 9.8L16 14.2',
  ],
  // A screen with an arrow pointing into it, the usual symbol for choosing where audio plays.
  output: [
    'M7.5 15.5H5.5a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1h13a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1h-2',
    'M12 12.5l4.5 5.5h-9z',
  ],
  refresh: ['M19 12a7 7 0 1 1-2.1-5', 'M19 4.8V8.6h-3.8'],
  qr: [
    'M4 4h6v6H4z',
    'M14 4h6v6h-6z',
    'M4 14h6v6H4z',
    'M14 14h2v2h-2z',
    'M18 14h2v6h-6v-2',
  ],
  host: ['M3.5 5.5h17v11h-17z', 'M9 19.5h6', 'M12 16.5v3'],
  check: ['M5 12.5l4.5 4.5L19 7.5'],
  fullscreen: [
    'M4 9V4.5h4.5',
    'M15.5 4.5H20V9',
    'M20 15v4.5h-4.5',
    'M8.5 19.5H4V15',
  ],
  collapse: ['M6 9.5l6 6 6-6'],
  search: ['M17 11a6 6 0 1 1-12 0a6 6 0 1 1 12 0Z', 'M15.5 15.5L20 20'],
  library: ['M8.5 4.5h11v11h-11z', 'M4.5 8.5v11h11'],
  heart: [
    'M12 19.2s-7.2-4.3-7.2-9.4A4 4 0 0 1 12 7.4a4 4 0 0 1 7.2 2.4c0 5.1-7.2 9.4-7.2 9.4Z',
  ],
  'heart-filled': [
    'M12 19.2s-7.2-4.3-7.2-9.4A4 4 0 0 1 12 7.4a4 4 0 0 1 7.2 2.4c0 5.1-7.2 9.4-7.2 9.4Z',
  ],
  shuffle: [
    'M4 17h2.2c1.5 0 2.5-.6 3.3-1.9l4.5-6.4c.8-1.2 1.8-1.8 3.3-1.8H20',
    'M4 7h2.2c1.2 0 2.1.4 2.9 1.3',
    'M14.9 15.7c.7.8 1.6 1.2 2.8 1.2H20',
    'M17.7 4.6L20.3 7l-2.6 2.4',
    'M17.7 14.6l2.6 2.4-2.6 2.4',
  ],
  repeat: [
    'M5 11V9.5A2.5 2.5 0 0 1 7.5 7H19',
    'M16.5 4.5L19 7l-2.5 2.5',
    'M19 13v1.5a2.5 2.5 0 0 1-2.5 2.5H5',
    'M7.5 14.5L5 17l2.5 2.5',
  ],
  'repeat-one': [
    'M5 11V9.5A2.5 2.5 0 0 1 7.5 7H19',
    'M16.5 4.5L19 7l-2.5 2.5',
    'M19 13v1.5a2.5 2.5 0 0 1-2.5 2.5H5',
    'M7.5 14.5L5 17l2.5 2.5',
    'M11 10.8l1.4-.9v4.4',
  ],
  back: ['M14.5 5.5L8 12l6.5 6.5'],
  bluetooth: ['M7 7.5l10 9-5 4.5V3l5 4.5-10 9'],
  wifi: [
    'M2.5 9.2a13.5 13.5 0 0 1 19 0',
    'M5.6 12.6a8.8 8.8 0 0 1 12.8 0',
    'M8.9 16a4 4 0 0 1 6.2 0',
    'M12 19.6h.01',
  ],
  close: ['M6.5 6.5l11 11', 'M17.5 6.5l-11 11'],
  ambient: [
    'M3.5 5.5h17v11h-17z',
    'M12 8.3a3.2 3.2 0 1 0 0 6.4a3.2 3.2 0 1 0 0-6.4Z',
    'M12 9.9v2.3l1.5 1',
  ],
  'playlist-add': [
    'M4 6.5h10',
    'M4 11.5h10',
    'M4 16.5h6',
    'M18 13.5v7',
    'M14.5 17h7',
  ],
  // A proscenium arch with a curtain on the stage line, for Theatre mode.
  theatre: [
    'M4 20V9.5a8 8 0 0 1 16 0V20',
    'M2.5 20h19',
    'M9 20v-5.5a3 3 0 0 1 6 0V20',
  ],
  microphone: [
    'M12 3.5a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0v-5a3 3 0 0 0-3-3Z',
    'M6 11.5a6 6 0 0 0 12 0',
    'M12 17.5v3',
    'M9 20.5h6',
  ],
};

const solid = new Set<IconName>([
  'play',
  'pause',
  'previous',
  'next',
  'heart-filled',
]);

const props = defineProps<{ name: IconName }>();

const paths = computed(() => iconPaths[props.name]);
const filled = computed(() => solid.has(props.name));
</script>

<template>
  <svg
    class="icon"
    :class="{ solid: filled }"
    viewBox="0 0 24 24"
    aria-hidden="true"
    focusable="false"
  >
    <path v-for="d in paths" :key="d" :d="d" />
  </svg>
</template>

<style scoped>
.icon {
  width: 1em;
  height: 1em;
  flex: none;
  fill: none;
  stroke: currentColor;
  stroke-width: 1.8;
  stroke-linecap: round;
  stroke-linejoin: round;
}

.icon.solid {
  fill: currentColor;
  stroke: none;
}
</style>
