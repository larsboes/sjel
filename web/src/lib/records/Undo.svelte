<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import { counted } from '#lib/ui/text.js';
	import { send } from './send.js';

	/** Says what the last change did and takes it back. */
	let { message = $bindable(), batch = $bindable() }: { message: string; batch: string } = $props();
	let busy = $state(false);

	async function undo() {
		busy = true;
		const answer = await send<{ undone: number; kept: number }>('POST', '/api/records/undo', { batch });
		busy = false;
		if ('problem' in answer) {
			message = answer.problem;
			return;
		}
		const { undone, kept } = answer.done;
		batch = '';
		message = kept
			? `${counted(undone, 'record')} back as before. ${counted(kept, 'record')} changed again since and kept the newer values.`
			: 'Undone.';
		await refreshAll();
	}
</script>

<div role="status">
	{#if message}
		<p>
			{message}
			{#if batch}<button class="button quiet" disabled={busy} onclick={undo}>Undo</button>{/if}
		</p>
	{/if}
</div>

<style>
	/* It keeps its place in the page for a screen reader, but takes no room while it is empty. */
	div:not(:has(p)) {
		position: absolute;
	}
	p {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0 0.5rem;
	}
</style>
