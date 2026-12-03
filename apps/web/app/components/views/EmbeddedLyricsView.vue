<script setup lang="ts">
import { computed } from 'vue';
import ArtworkImage from '~/components/common/ArtworkImage.vue';
import EmptyState from '~/components/common/EmptyState.vue';
import LyricsPanel from '~/components/lyrics/LyricsPanel.vue';
import TransportControls from '~/components/player/TransportControls.vue';
import { useHostStore } from '~/stores/host';

const host = useHostStore();
const song = computed(() => host.current?.song ?? null);

const hasLyrics = computed(
  () => host.current !== null && (host.lyricsLoading || host.lyricsStatus > 0),
);
</script>

<template>
  <section v-if="song !== null && hasLyrics" class="embedded-lyrics-view">
    <header class="lyrics-song">
      <ArtworkImage
        class="lyrics-cover"
        :url="song.artworkUrl"
        :motion-url="host.motionUrl"
        :alt="`${song.title} by ${song.artist}`"
      />
      <div class="lyrics-song-copy">
        <strong>{{ song.title }}</strong>
        <span>{{ song.artist }}</span>
      </div>
      <TransportControls
        compact
        :is-playing="host.isPlaying"
        :disabled="!host.canControl"
        :pending="host.pendingControls"
        @previous="host.skipPrevious"
        @toggle="host.togglePlayback"
        @next="host.skipNext"
      />
    </header>
    <LyricsPanel class="lyrics-full" immersive />
  </section>
  <EmptyState
    v-else
    icon="lyrics"
    :title="song === null ? 'Nothing is playing' : 'Lyrics are unavailable'"
    :body="
      song === null
        ? 'Start music in Music on Cadenza Host.'
        : 'Synced lyrics appear here when Cadenza Host has them for this song.'
    "
  />
</template>

<style scoped>
.embedded-lyrics-view {
  display: grid;
  grid-template-rows: auto minmax(0, 1fr);
  gap: 22px;
  height: 100%;
  min-height: 0;
}

.lyrics-song {
  display: grid;
  grid-template-columns: 56px minmax(0, 1fr) auto;
  align-items: center;
  gap: 14px;
  min-width: 0;
  padding: 0 12px;
}

.lyrics-cover {
  width: 56px;
  height: 56px;
  border-radius: var(--radius-control);
}

.lyrics-song-copy {
  display: grid;
  gap: 3px;
  min-width: 0;
}

.lyrics-song-copy strong,
.lyrics-song-copy span {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.lyrics-song-copy span {
  color: var(--color-text-secondary);
  font-size: 14px;
}

.lyrics-full {
  min-height: 0;
}
</style>
