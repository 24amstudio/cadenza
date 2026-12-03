<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref, watch } from 'vue';
import AmbientScreen from '~/components/app/AmbientScreen.vue';
import AppSidebar from '~/components/app/AppSidebar.vue';
import BrowseDetailView from '~/components/browse/BrowseDetailView.vue';
import ConnectionBanner from '~/components/app/ConnectionBanner.vue';
import MobileTabBar from '~/components/app/MobileTabBar.vue';
import QueueStatusBanner from '~/components/app/QueueStatusBanner.vue';
import ToastRegion from '~/components/app/ToastRegion.vue';
import PlayerBar from '~/components/player/PlayerBar.vue';
import PairingView from '~/components/pairing/PairingView.vue';
import LibraryView from '~/components/views/LibraryView.vue';
import NowPlayingView from '~/components/views/NowPlayingView.vue';
import SearchView from '~/components/views/SearchView.vue';
import SettingsView from '~/components/views/SettingsView.vue';
import UpNextView from '~/components/views/UpNextView.vue';
import { ambientIdleMs } from '~/lib/ambient';
import { browseKey } from '~/lib/browse';
import { showNotification } from '~/lib/browserNotifications';
import { IdleTimer } from '~/lib/idleTimer';
import { createSongChangeDetector, documentTitle } from '~/lib/songAlerts';
import { useHostStore } from '~/stores/host';
import { useLibraryStore } from '~/stores/library';
import { usePreferencesStore } from '~/stores/preferences';
import { useUiStore } from '~/stores/ui';
import EmbeddedLyricsView from '~/components/views/EmbeddedLyricsView.vue';
import AppIcon from '~/components/common/AppIcon.vue';
import type { EmbeddedHostSession } from '~/lib/host/embeddedSession';

const props = defineProps<{ embeddedSession: EmbeddedHostSession | null }>();

const host = useHostStore();
const ui = useUiStore();
const embeddedMode = computed(() => props.embeddedSession !== null);

const embeddedTab = ref<'now-playing' | 'lyrics' | 'up-next' | 'search'>(
  'now-playing',
);

const lyricsAvailable = computed(
  () => host.current !== null && (host.lyricsLoading || host.lyricsStatus > 0),
);

watch(
  () => ui.view,
  (view) => {
    if (view === 'up-next' || view === 'search') embeddedTab.value = view;
    else if (view === 'now-playing' && embeddedTab.value !== 'lyrics')
      embeddedTab.value = 'now-playing';
  },
);

watch(lyricsAvailable, (available) => {
  if (!available && embeddedTab.value === 'lyrics')
    embeddedTab.value = 'now-playing';
});

// Creating the store applies the saved theme at startup, not only when Settings opens.
const preferences = usePreferencesStore();

// Creating the library store starts recording plays, so a song heard before the Library page opens is still kept.
useLibraryStore();

// The tab title names the song that is playing, so a background tab still shows it.
watch(
  () => host.current?.song ?? null,
  (song) => {
    document.title = documentTitle(song);
  },
  { immediate: true },
);

// A new play after a known one is announced. The first play seen only sets the baseline, so opening the page or
// reconnecting does not alert about a song that was already playing.
const songChanged = createSongChangeDetector();

watch(
  () => host.current?.occurrenceId ?? null,
  (occurrenceId) => {
    if (!songChanged.observe(occurrenceId) || !preferences.songNotifications) {
      return;
    }

    const song = host.current?.song;

    if (song !== undefined) showNotification(song.title, song.artist);
  },
);

// Pairing starts a new session, so the first song from another Host is a baseline rather than a change.
watch(
  () => host.phase,
  (phase) => {
    if (phase === 'pairing') songChanged.reset();
  },
);

// Until a Host is paired, the page is only the pairing surface. Once paired, the player stays visible even while
// reconnecting so the last known state remains readable. A Bluetooth session that ended needs a click to reopen, so
// it also returns to that surface.
const needsPairing = computed(
  () =>
    !embeddedMode.value &&
    ['unpaired', 'pairing', 'pairing-failed', 'bluetooth-idle'].includes(
      host.phase,
    ),
);

// The full-screen player needs a song to show. Pairing has no full-screen mode.
const immersive = computed(
  () =>
    !embeddedMode.value &&
    ui.immersive &&
    host.current !== null &&
    !needsPairing.value,
);

// Sidebar, player, and tab bar are left out while the full-screen player is open.
const showChrome = computed(
  () => !embeddedMode.value && !needsPairing.value && !immersive.value,
);

const ambientIdle = new IdleTimer({
  timeoutMs: ambientIdleMs,
  schedule: (callback, delayMs) => {
    const handle = setTimeout(callback, delayMs);

    return () => clearTimeout(handle);
  },
  onChange: (idle) => {
    if (idle) ui.openAmbient();
  },
});

watch(
  () =>
    preferences.ambientAfterIdle &&
    host.current !== null &&
    !ui.ambientOpen &&
    !embeddedMode.value,
  (enabled) => {
    ambientIdle.setEnabled(enabled);
  },
  { immediate: true },
);

watch(
  () => host.current === null,
  (noSong) => {
    if (noSong) ui.closeAmbient();
  },
);

function onActivity(): void {
  ambientIdle.activity();
}

// Escape leaves the full-screen player, as the exit control does.
function onKeydown(event: KeyboardEvent): void {
  if (event.key === 'Escape' && ui.immersive) ui.setImmersive(false);
}

onMounted(() => {
  window.addEventListener('keydown', onKeydown);
  window.addEventListener('keydown', onActivity);
  window.addEventListener('pointermove', onActivity);
  window.addEventListener('pointerdown', onActivity);
  window.addEventListener('wheel', onActivity, { passive: true });

  if (embeddedMode.value) {
    ui.setImmersive(false);
    ui.showView('now-playing');
    embeddedTab.value = 'now-playing';
  }

  host.start(props.embeddedSession);
});

onUnmounted(() => {
  window.removeEventListener('keydown', onKeydown);
  window.removeEventListener('keydown', onActivity);
  window.removeEventListener('pointermove', onActivity);
  window.removeEventListener('pointerdown', onActivity);
  window.removeEventListener('wheel', onActivity);
  ambientIdle.setEnabled(false);

  if (embeddedMode.value) host.stopEmbedded();
});

function selectEmbeddedTab(
  tab: 'now-playing' | 'lyrics' | 'up-next' | 'search',
) {
  embeddedTab.value = tab;

  if (tab === 'lyrics') {
    ui.revealLyrics();

    return;
  }

  ui.setImmersive(false);
  ui.showView(tab);
}
</script>

<template>
  <div
    class="app-shell"
    :class="{
      'is-pairing': needsPairing,
      'is-immersive': immersive,
      'is-embedded': embeddedMode,
    }"
  >
    <nav v-if="embeddedMode" class="embedded-tabs" aria-label="Music workspace">
      <button
        class="embedded-tab"
        :class="{ active: embeddedTab === 'now-playing' }"
        type="button"
        :aria-current="embeddedTab === 'now-playing' ? 'page' : undefined"
        @click="selectEmbeddedTab('now-playing')"
      >
        <AppIcon class="tab-icon" name="now" />
        <span>Now Playing</span>
      </button>
      <button
        v-if="lyricsAvailable"
        class="embedded-tab"
        :class="{ active: embeddedTab === 'lyrics' }"
        type="button"
        :aria-current="embeddedTab === 'lyrics' ? 'page' : undefined"
        @click="selectEmbeddedTab('lyrics')"
      >
        <AppIcon class="tab-icon" name="lyrics" />
        <span>Lyrics</span>
      </button>
      <button
        class="embedded-tab"
        :class="{ active: embeddedTab === 'up-next' }"
        type="button"
        :aria-current="embeddedTab === 'up-next' ? 'page' : undefined"
        @click="selectEmbeddedTab('up-next')"
      >
        <AppIcon class="tab-icon" name="queue" />
        <span>Up Next</span>
      </button>
      <button
        class="embedded-tab"
        :class="{ active: embeddedTab === 'search' }"
        type="button"
        :aria-current="embeddedTab === 'search' ? 'page' : undefined"
        @click="selectEmbeddedTab('search')"
      >
        <AppIcon class="tab-icon" name="search" />
        <span>Search</span>
      </button>
    </nav>

    <AppSidebar v-if="showChrome" class="sidebar" />

    <main class="content" :class="{ 'embedded-content': embeddedMode }">
      <PairingView v-if="needsPairing" />
      <template v-else>
        <ConnectionBanner v-if="!embeddedMode" />
        <div
          v-if="embeddedMode && host.phase !== 'connected'"
          class="embedded-connection"
          role="status"
        >
          <span>
            {{
              host.phase === 'reconnecting'
                ? 'Reconnecting to Cadenza Host…'
                : 'Connecting to Cadenza Host…'
            }}
          </span>
          <button
            v-if="host.attempt >= 3"
            class="text-button"
            type="button"
            @click="host.retry()"
          >
            Try again
          </button>
        </div>
        <QueueStatusBanner />
        <BrowseDetailView
          v-if="ui.browseTarget !== null"
          :key="browseKey(ui.browseTarget.request)"
          :target="ui.browseTarget"
        />
        <EmbeddedLyricsView
          v-else-if="embeddedMode && embeddedTab === 'lyrics'"
        />
        <NowPlayingView
          v-else-if="ui.view === 'now-playing'"
          :immersive="immersive"
        />
        <UpNextView v-else-if="ui.view === 'up-next'" />
        <SearchView v-else-if="ui.view === 'search'" :embedded="embeddedMode" />
        <LibraryView v-else-if="!embeddedMode && ui.view === 'library'" />
        <SettingsView v-else-if="!embeddedMode" />
      </template>
    </main>

    <div v-if="showChrome" class="player-slot">
      <PlayerBar />
    </div>
    <MobileTabBar v-if="showChrome" class="tabs" />
    <ToastRegion />
    <AmbientScreen v-if="ui.ambientOpen && !embeddedMode" />
  </div>
</template>

<style scoped>
.app-shell {
  display: grid;
  height: 100dvh;
  grid-template-columns: 232px minmax(0, 1fr);
  grid-template-rows: minmax(0, 1fr) auto;
  grid-template-areas:
    'sidebar content'
    'sidebar player';
  background: var(--color-canvas);
}

.app-shell.is-embedded {
  grid-template-columns: minmax(0, 1fr);
  grid-template-rows: 54px minmax(0, 1fr);
  grid-template-areas:
    'workspace-nav'
    'content';
  background: transparent;
}

.embedded-tabs {
  grid-area: workspace-nav;
  display: flex;
  align-items: center;
  gap: 4px;
  padding: 7px 20px;
  border-bottom: 1px solid var(--color-separator);
  background: var(--color-chrome);
}

.embedded-tab {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  min-height: 36px;
  padding: 0 14px;
  border: 0;
  border-radius: 999px;
  background: transparent;
  color: var(--color-text-secondary);
  font-size: 14px;
  font-weight: 590;
  white-space: nowrap;
  transition:
    background-color 160ms var(--ease-standard),
    color 160ms;
}

.embedded-tab:hover {
  background: var(--color-fill);
  color: var(--color-text);
}

.embedded-tab.active {
  background: var(--color-fill-strong);
  color: var(--color-text);
}

@media (max-width: 519px) {
  .embedded-tabs {
    gap: 2px;
    padding: 7px 12px;
  }

  .embedded-tab {
    padding: 0 10px;
    font-size: 13px;
  }

  .embedded-tab .tab-icon {
    display: none;
  }
}

.app-shell.is-pairing {
  grid-template-columns: minmax(0, 1fr);
  grid-template-areas: 'content';
}

.sidebar {
  grid-area: sidebar;
}

.content {
  grid-area: content;
  min-height: 0;
  overflow-y: auto;
  padding: 28px clamp(18px, 4vw, 48px) 48px;
  scroll-padding-top: 24px;
}

.embedded-content {
  padding: 24px clamp(20px, 3.5vw, 52px) 30px;
  background: transparent;
}

.embedded-connection {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  margin: 0 auto 16px;
  padding: 9px 14px;
  border-radius: var(--radius-control);
  background: var(--color-fill);
  color: var(--color-text-secondary);
  font-size: 13px;
}

.is-pairing .content {
  padding: 0;
}

.player-slot {
  grid-area: player;
}

.tabs {
  display: none;
}

@media (max-width: 719px) {
  .app-shell,
  .app-shell.is-pairing {
    grid-template-columns: minmax(0, 1fr);
    grid-template-rows: minmax(0, 1fr) auto auto;
    grid-template-areas:
      'content'
      'player'
      'tabs';
  }

  .sidebar {
    display: none;
  }

  .content {
    padding: 18px 16px 32px;
  }

  .tabs {
    display: grid;
    grid-area: tabs;
  }
}

/* Full screen takes the whole window. The chrome is not rendered, so the content area gets all of it. */
.app-shell.is-immersive {
  background: #0a0708;
  grid-template-columns: minmax(0, 1fr);
  grid-template-rows: minmax(0, 1fr);
  grid-template-areas: 'content';
}

.is-immersive .content {
  overflow: hidden;
  padding: 20px clamp(18px, 3vw, 40px);
}
</style>
