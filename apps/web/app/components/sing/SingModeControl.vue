<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import AppIcon from '~/components/common/AppIcon.vue';
import { useHostStore } from '~/stores/host';

const host = useHostStore();

const busy = ref(false);
const vocalDraft = ref<number | null>(null);
const failureDialog = ref<HTMLDialogElement | null>(null);

const sing = computed(() => host.snapshot?.sing ?? null);
const occurrence = computed(() => host.snapshot?.current?.occurrenceId ?? null);

const available = computed(
  () => host.capabilities.includes('sing.mode') && sing.value !== null,
);

const active = computed(() => sing.value?.status === 'active');
const failed = computed(() => sing.value?.status === 'failed');
const preparing = computed(() => sing.value?.status === 'preparing');

const level = computed(() => vocalDraft.value ?? sing.value?.vocalPercent ?? 0);

const disabled = computed(
  () =>
    !host.connected ||
    occurrence.value === null ||
    preparing.value ||
    busy.value,
);

const summary = computed(() => {
  if (occurrence.value === null) return 'Play a song to use Sing mode.';

  if (failed.value) return 'Sing could not start.';

  if (preparing.value) return 'Preparing the vocal separator.';

  return null;
});

function toggle(): void {
  const current = occurrence.value;

  if (current === null) return;

  busy.value = true;

  if (active.value) host.stopSing(current);
  else host.startSing(current);
}

function retry(): void {
  failureDialog.value?.close();
  toggle();
}

function sliderValue(event: Event): number | null {
  return event.target instanceof HTMLInputElement
    ? Number(event.target.value)
    : null;
}

function previewVocal(event: Event): void {
  vocalDraft.value = sliderValue(event);
}

function commitVocal(event: Event): void {
  const current = occurrence.value;
  const percent = sliderValue(event);

  if (current === null || percent === null) return;

  host.setSingVocal(current, percent);
}

watch(
  () => host.snapshot,
  () => {
    busy.value = false;
  },
);

watch(
  () => sing.value?.vocalPercent,
  () => {
    vocalDraft.value = null;
  },
);

watch(failed, (isFailed) => {
  if (isFailed) failureDialog.value?.showModal();
});
</script>

<template>
  <div v-if="available" class="sing-mode">
    <div class="sing-head">
      <button
        type="button"
        class="sing-toggle"
        :aria-pressed="active"
        aria-label="Sing"
        title="Sing"
        :disabled="disabled"
        @click="toggle"
      >
        <AppIcon name="microphone" />
      </button>
      <span v-if="summary" class="sing-summary" role="status">{{
        summary
      }}</span>
    </div>
    <label v-if="active" class="sing-level">
      <span>Vocal level {{ level }}%</span>
      <input
        type="range"
        min="0"
        max="100"
        step="1"
        :value="level"
        :disabled="!host.connected"
        @input="previewVocal"
        @change="commitVocal"
      />
    </label>
    <Teleport to="body">
      <dialog
        ref="failureDialog"
        class="sing-failure"
        aria-labelledby="sing-failure-title"
        aria-describedby="sing-failure-text"
      >
        <h2 id="sing-failure-title" class="sing-failure-title">
          Sing couldn't start
        </h2>
        <p id="sing-failure-text" class="sing-failure-text">
          {{ sing?.issue ?? 'Local audio processing is unavailable.' }}
        </p>
        <div class="sing-failure-actions">
          <button
            type="button"
            class="sing-button"
            @click="failureDialog?.close()"
          >
            Close
          </button>
          <button
            type="button"
            class="sing-button primary"
            :disabled="!host.connected"
            @click="retry"
          >
            Retry
          </button>
        </div>
      </dialog>
    </Teleport>
  </div>
</template>

<style scoped>
.sing-mode {
  display: grid;
  justify-items: center;
  gap: 8px;
  width: 100%;
}

.sing-head {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: center;
  gap: 12px;
}

.sing-toggle {
  display: grid;
  place-items: center;
  width: 40px;
  height: 40px;
  border: 0;
  border-radius: 999px;
  background: transparent;
  color: var(--color-text-secondary);
  font-size: 20px;
  cursor: pointer;
}

.sing-button {
  min-height: 40px;
  padding: 0 18px;
  border: 0;
  border-radius: 999px;
  background: var(--color-fill);
  color: var(--color-text);
  font: inherit;
  font-size: 14px;
  font-weight: 650;
  cursor: pointer;
}

.sing-toggle:hover:not(:disabled) {
  background: var(--color-fill);
}

.sing-button:hover {
  background: var(--color-fill-strong);
}

.sing-toggle[aria-pressed='true'],
.sing-toggle[aria-pressed='true']:hover:not(:disabled) {
  background: var(--color-accent);
  color: var(--color-on-accent);
}

.sing-toggle:disabled,
.sing-button:disabled {
  opacity: 0.45;
  cursor: default;
}

.sing-toggle:focus-visible,
.sing-button:focus-visible,
.sing-level input:focus-visible {
  outline: 2px solid var(--color-accent);
  outline-offset: 3px;
}

.sing-summary {
  color: var(--color-text-secondary);
  font-size: 13px;
}

.sing-level {
  display: grid;
  gap: 6px;
  width: min(100%, 360px);
  color: var(--color-text-secondary);
  font-size: 13px;
  font-variant-numeric: tabular-nums;
}

.sing-level input {
  width: 100%;
  accent-color: var(--color-accent);
}

.sing-failure {
  width: min(340px, calc(100vw - 32px));
  margin: auto;
  padding: 20px;
  border: 1px solid var(--color-separator);
  border-radius: 20px;
  background: var(--color-surface);
  color: var(--color-text);
  box-shadow: 0 12px 32px rgb(0 0 0 / 0.28);
}

.sing-failure::backdrop {
  background: rgb(0 0 0 / 0.4);
}

.sing-failure-title {
  margin: 0 0 8px;
  font-size: 17px;
  font-weight: 600;
}

.sing-failure-text {
  margin: 0 0 16px;
  color: var(--color-text-secondary);
  font-size: 14px;
}

.sing-failure-actions {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}

.sing-button.primary {
  background: var(--color-accent);
  color: var(--color-on-accent);
}
</style>
