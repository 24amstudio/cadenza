<script setup lang="ts">
import { onMounted, ref } from 'vue';
import AppShell from '~/components/app/AppShell.vue';
import MediaSessionBridge from '~/components/app/MediaSessionBridge.vue';
import SharedLinkDialog from '~/components/app/SharedLinkDialog.vue';
import SingPageView from '~/components/sing/SingPageView.vue';
import TvStageView from '~/components/stage/TvStageView.vue';
import { readEmbeddedHostSession } from '~/lib/host/embeddedSession';
import { sharedSongId } from '~/lib/shareLink';
import { useHostStore } from '~/stores/host';

// `/tv` is the 10-foot stage for a TV browser. `/sing` is the Sing window on the Host's Mac. Every other path is the Remote.
const isStage =
  typeof window !== 'undefined' && /^\/tv\/?$/.test(window.location.pathname);

const isSingPage =
  typeof window !== 'undefined' && /^\/sing\/?$/.test(window.location.pathname);

const embeddedSession = readEmbeddedHostSession();

if (embeddedSession !== null && typeof document !== 'undefined') {
  document.documentElement.classList.add('host-embedded');
}

// An Apple Music link shared into the installed Remote arrives as the share target's query. It is read once, then the
// query is removed so a reload does not offer it again.
const sharedSong = ref<string | null>(null);

onMounted(() => {
  if (isSingPage) return;

  if (embeddedSession !== null) {
    if (window.location.search !== '')
      window.history.replaceState(null, '', window.location.pathname);

    return;
  }

  const params = new URLSearchParams(window.location.search);

  const shared = [params.get('url'), params.get('text'), params.get('title')]
    .filter((value): value is string => value !== null && value.length > 0)
    .join(' ');

  if (shared.length > 0) sharedSong.value = sharedSongId(shared);

  // The TV's QR code links here with its PIN. A paired Remote approves that TV, and only the PIN is read from the URL.
  const stagePin = params.get('stage');

  if (stagePin !== null && /^[0-9]{4}$/.test(stagePin))
    useHostStore().approveStage(stagePin);

  if (params.size > 0) {
    window.history.replaceState(null, '', window.location.pathname);
  }
});
</script>

<template>
  <TvStageView v-if="isStage" />
  <SingPageView v-else-if="isSingPage" />
  <template v-else>
    <AppShell :embedded-session="embeddedSession" />
    <MediaSessionBridge />
    <SharedLinkDialog
      v-if="embeddedSession === null && sharedSong !== null"
      :song-id="sharedSong"
      @close="sharedSong = null"
    />
  </template>
</template>
