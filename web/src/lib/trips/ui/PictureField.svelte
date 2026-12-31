<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';
	import { shrink, upload } from '#lib/life/picture.js';
	import Icon from './Icon.svelte';

	/** The picture of the trip. The original stays in Photos, and the app stores a smaller copy without its position. */
	let { picture, save }: { picture: string; /** Null when it is saved, else the reason why not. */ save: (picture: string) => Promise<string | null> } = $props();
	let busy = $state(false);
	let problem = $state('');

	async function take(input: HTMLInputElement) {
		const file = input.files?.[0];
		// The same file can be chosen again after a problem.
		input.value = '';
		if (!file || busy) return;
		busy = true;
		const shrunk = await shrink(file);
		const stored = shrunk ? await upload(shrunk) : { problem: 'This browser cannot read the file as a picture.' };
		problem = 'problem' in stored ? stored.problem : ((await save(stored.id)) ?? '');
		busy = false;
	}
	async function remove() {
		busy = true;
		problem = (await save('')) ?? '';
		busy = false;
	}
</script>

<div class="field" aria-busy={busy}>
	{#if picture}<div class="shown"><Picture id={picture} /></div>{/if}
	<div class="choices">
		<label class="button"><input type="file" accept="image/*" disabled={busy} onchange={({ currentTarget }) => take(currentTarget)} /><Icon name="camera" />{busy ? 'Saving …' : picture ? 'Change the picture' : 'Add a picture'}</label>
		{#if picture}<button type="button" class="button quiet" disabled={busy} onclick={remove}>Remove</button>{/if}
	</div>
	{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
</div>

<style>
	.shown {
		position: relative;
		height: 9rem;
		margin-bottom: 0.5rem;
		border-radius: var(--radius);
	}
	.choices {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	input {
		position: absolute;
		width: 1px;
		opacity: 0;
	}
	label {
		cursor: pointer;
	}
	label:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
</style>
