<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import RecordPage from '#lib/records/RecordPage.svelte';

	let { data } = $props();
	const ANSWERS = [['go', 'Go'], ['maybe', 'Maybe'], ['not', 'Not']] as const;
	const now = $derived(data.record.fields.verdict ?? '');
	/** The same answer again takes it back. */
	const judge = (saved: Saved, verdict: string, word: string) =>
		saved.change('events', [{ id: data.record.id, revision: data.record.revision, values: { verdict: now === verdict ? '' : verdict } }], now === verdict ? 'No verdict.' : `${word}.`);
</script>

<RecordPage {data} without="verdict">
	{#snippet lead(saved)}
		<div class="answers" role="group" aria-label="Verdict">
			{#each ANSWERS as [verdict, word] (verdict)}
				<button type="button" class={['button', { primary: now === verdict }]} aria-pressed={now === verdict} disabled={saved.busy} onclick={() => judge(saved, verdict, word)}>{word}</button>
			{/each}
		</div>
	{/snippet}
</RecordPage>

<style>
	.answers {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
</style>
