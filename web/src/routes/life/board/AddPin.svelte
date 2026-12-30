<script lang="ts">
	import AreaField from '#lib/life/AreaField.svelte';
	import { shrink, upload, type Shrunk } from '#lib/life/picture.js';
	import { sizeFor } from '#lib/life/layout.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Sheet from '#lib/trips/ui/Sheet.svelte';

	export type Fresh = { id: string; name: string; area: string; values: Record<string, string>; size: { width: number; height: number } };
	type Props = {
		areas: string[];
		area: string;
		/** Pictures that were pasted or dropped on the board. */
		files: File[];
		/** False when it was not saved. Then the sheet stays open. */
		add: (pin: Fresh) => Promise<boolean>;
		problem: string;
		onclose: () => void;
	};
	let { areas, area: start, files, add, problem: refused, onclose }: Props = $props();
	let kind = $state<'' | 'picture' | 'line' | 'link'>('');
	let area = $derived(start);
	let why = $state('');
	let line = $state('');
	let url = $state('');
	let pictures = $state.raw<{ id: string; shrunk: Shrunk }[]>([]);
	let reading = $state(false);
	let busy = $state(false);
	let problem = $state('');
	// A second try after a lost answer sends the same ID, so it cannot add the pin twice.
	const id = crypto.randomUUID();

	async function take(chosen: File[]) {
		if (!chosen.length) return;
		kind = 'picture';
		reading = true;
		problem = '';
		const found: typeof pictures = [];
		// One after the other, because a phone has little memory for large photos.
		for (const file of chosen) {
			const shrunk = await shrink(file);
			if (shrunk) found.push({ id: crypto.randomUUID(), shrunk });
			else problem = `“${file.name}” is no picture that this browser can read.`;
		}
		pictures = [...pictures, ...found];
		if (!pictures.length) kind = '';
		reading = false;
	}
	$effect(() => void take(files));

	const short = (text: string) => text.trim().split('\n')[0]!.slice(0, 80);
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy || reading) return;
		busy = true;
		problem = '';
		if (kind === 'picture') {
			while (pictures.length) {
				const [{ id, shrunk }] = pictures as [(typeof pictures)[number]];
				const stored = await upload(shrunk);
				if ('problem' in stored) {
					problem = stored.problem;
					break;
				}
				if (!(await add({ id, name: short(why) || 'Picture', area, values: { why, picture: stored.id }, size: sizeFor(shrunk.ratio) }))) break;
				pictures = pictures.slice(1);
			}
			if (!pictures.length) return onclose();
		} else {
			const words: Record<string, string> = kind === 'line' ? { line } : { line, url };
			const name = short(line) || URL.parse(url)?.hostname || 'Link';
			if (await add({ id, name, area, values: { ...words, why }, size: sizeFor(0.6) })) return onclose();
		}
		busy = false;
	}
	/** The page policy allows no picture from memory in an image element, so the drawing itself shows. */
	const preview = (canvas: HTMLCanvasElement) => (box: HTMLElement) => {
		box.replaceChildren(canvas);
	};
</script>

<Sheet title={{ '': 'Add to the board', picture: 'What draws you to it?', line: 'A line', link: 'A link' }[kind]} {onclose}>
	{#if !kind}
		<div class="kinds">
			<label><input type="file" accept="image/*" multiple onchange={({ currentTarget }) => take([...(currentTarget.files ?? [])])} /><Icon name="camera" />Picture</label>
			<button type="button" onclick={() => (kind = 'line')}><Icon name="note" />Line</button>
			<button type="button" onclick={() => (kind = 'link')}><Icon name="link" />Link</button>
		</div>
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
	{:else}
		<form onsubmit={save}>
			{#if kind === 'picture'}
				<div class="previews" aria-live="polite">
					{#each pictures as one (one.id)}<div {@attach preview(one.shrunk.preview)}></div>{/each}
					{#if reading}<p class="muted">Reading the picture …</p>{/if}
				</div>
			{:else}
				{#if kind === 'link'}
					<div class="field"><label for="pin-url">Web address</label><input id="pin-url" class="input" type="url" placeholder="https://" autocomplete="off" required bind:value={url} /></div>
				{/if}
				<div class="field">
					<label for="pin-line">{kind === 'line' ? 'Your line, or a quote' : 'Title'}</label>
					<textarea id="pin-line" class="input" rows="2" required={kind === 'line'} bind:value={line}></textarea>
				</div>
			{/if}
			<div class="field"><label for="pin-why">Why, in one line</label><input id="pin-why" class="input" autocomplete="off" maxlength="500" bind:value={why} /></div>
			<AreaField bind:value={area} {areas} />
			{#if problem || (busy === false && refused)}<p class="notice" role="alert">{problem || refused}</p>{/if}
			<button class="button primary" disabled={busy || reading}>{busy ? 'Saving …' : pictures.length > 1 ? `Add ${pictures.length} pictures` : 'Add'}</button>
		</form>
	{/if}
</Sheet>

<style>
	.kinds {
		display: grid;
		grid-template-columns: repeat(3, minmax(0, 1fr));
		gap: 0.625rem;
	}
	.kinds > * {
		position: relative;
		display: grid;
		justify-items: center;
		align-content: center;
		gap: 0.375rem;
		height: 5.5rem;
		border: 0;
		border-radius: 1.25rem;
		background: var(--fill);
		font-size: 0.9375rem;
		font-weight: 570;
		cursor: pointer;
	}
	.kinds input {
		position: absolute;
		inset: 0;
		width: 100%;
		opacity: 0;
		cursor: pointer;
	}
	.kinds label:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	.previews {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: 14rem;
		overflow-x: auto;
	}
	.previews :global(canvas) {
		display: block;
		max-width: min(20rem, 80vw);
		height: 14rem;
		border-radius: 1.25rem;
		object-fit: contain;
	}
</style>
