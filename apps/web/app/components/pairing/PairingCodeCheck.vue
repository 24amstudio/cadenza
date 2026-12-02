<script setup lang="ts">
import { ref } from 'vue';
import { useHostStore } from '~/stores/host';

const host = useHostStore();
const answered = ref(false);

function answer(matches: boolean): void {
  answered.value = true;
  host.answerPairingCode(matches);
}
</script>

<template>
  <div class="pairing-check" role="group" aria-label="Pairing code">
    <p class="pairing-code">{{ host.pairingCode }}</p>
    <p v-if="answered" class="pairing-waiting">
      Waiting for Cadenza Host to confirm this browser.
    </p>
    <div v-else class="pairing-choices">
      <button class="code-action" type="button" @click="answer(true)">
        Codes match
      </button>
      <button class="code-secondary" type="button" @click="answer(false)">
        Different
      </button>
    </div>
  </div>
</template>

<style scoped>
.pairing-check {
  display: grid;
  gap: 16px;
  justify-items: center;
  width: 100%;
  margin-top: 6px;
}

.pairing-code {
  font-size: 40px;
  font-weight: 650;
  font-variant-numeric: tabular-nums;
  letter-spacing: 0.12em;
}

.pairing-waiting {
  color: var(--color-text-secondary);
  font-size: 15px;
}

.pairing-choices {
  display: flex;
  flex-wrap: wrap;
  justify-content: center;
  gap: 10px;
}

.code-action,
.code-secondary {
  height: 44px;
  padding: 0 18px;
  border: 0;
  border-radius: var(--radius-control);
  font-size: 15px;
  font-weight: 600;
}

.code-action {
  background: var(--color-accent);
  color: var(--color-on-accent);
}

.code-secondary {
  background: var(--color-fill);
  color: var(--color-text);
}
</style>
