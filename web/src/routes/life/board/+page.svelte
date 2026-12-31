<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { page } from '$app/state';
	import { makeRoom, placeFor, sizeFor, tidy, type Placed } from '#lib/life/layout.js';
	import LifeTabs from '#lib/life/LifeTabs.svelte';
	import NewGoal from '#lib/life/NewGoal.svelte';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved, upper } from '#lib/life/saved.svelte.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import type { Pin } from '#lib/server/life/views.js';
	import AddPin, { type Fresh } from './AddPin.svelte';
	import type Canvas from './Canvas.svelte';
	import PinSheet from './PinSheet.svelte';

	let { data } = $props();
	const saved = new Saved();
	let area = $state(untrack(() => page.url.searchParams.get('area') ?? ''));
	let mode = $state<'look' | 'arrange' | 'choose'>('look');
	let chosen = $state.raw(new Set<string>());
	let opened = $state(untrack(() => page.url.searchParams.get('pin') ?? ''));
	let adding = $state<File[] | null>(null);
	let making = $state.raw<Pin[] | null>(null);
	let linking = $state(false);
	let goalId = $state(untrack(() => page.url.searchParams.get('goal') ?? ''));
	const live = $derived(new Set(data.pins.map((p) => p.id)));
	const pictured = $derived(data.goals.filter((g) => live.has(g.cover) || g.pinIds.some((id) => live.has(id))));
	const goal = $derived(pictured.find((g) => g.id === goalId));
	const highlighted = $derived(new Set(goal ? [...goal.pinIds, goal.cover].filter(Boolean) : []));
	const pin = $derived(data.pins.find(({ id }) => id === opened));
	const pinAreas = $derived([...new Set(data.pins.map((one) => one.area).filter(Boolean))].sort((a, b) => a.localeCompare(b, 'en')));

	/** A pin from outside, such as an import, can have no place yet. It gets one here, and keeps it with the next move. */
	const placed = $derived.by(() => {
		const all: Placed[] = data.pins.flatMap(({ id, area, box }) => (box ? [{ id, area, box }] : []));
		// A pin from the share sheet of the iPhone has a shape, but no place yet.
		for (const { id, area, size, box } of data.pins) if (!box) all.push({ id, area, box: placeFor(all, area, size ?? sizeFor(0.75)) });
		return all;
	});

	// Only the browser draws the canvas, and only this page loads its code.
	let board = $state<ReturnType<typeof Canvas>>();
	let Loaded = $state.raw<typeof Canvas>();
	let failed = $state(false);
	onMount(() => void import('./Canvas.svelte').then((module) => (Loaded = module.default), () => (failed = true)));

	const boxValues = ({ x, y, width, height }: Placed['box']) => ({ x: String(x), y: String(y), width: String(width), height: String(height) });
	const revisionOf = (id: string) => data.pins.find((one) => one.id === id)!.revision;
	const move = (moved: Placed[], done: string) =>
		saved.change('pins', moved.map(({ id, area, box }) => ({ id, revision: revisionOf(id), values: { ...boxValues(box), ...(data.pins.find((one) => one.id === id)!.area === area ? {} : { area }) } })), done);
	let redraw = $state(0);
	async function moved(list: Placed[]) {
		const to = list.length === 1 && list[0]!.area !== placed.find(({ id }) => id === list[0]!.id)!.area ? list[0]!.area : '';
		// A move that was not saved goes back to its place.
		if (!(await move(list, to ? `Moved to ${upper(to)}.` : 'Moved.'))) redraw++;
	}
	async function add({ id, name, area: word, values, size }: Fresh): Promise<boolean> {
		const inArea = word.trim().toLowerCase();
		const box = placeFor(placed, inArea, size);
		if (!(await saved.add('pins', { id, name, values: { ...values, area: inArea, ...boxValues(box) } }, 'Added.'))) return false;
		const { batch } = saved;
		const room = makeRoom(placed, inArea);
		// The undo stays the one of the new pin.
		if (room.length && (await move(room, ''))) [saved.message, saved.batch] = ['Added.', batch];
		requestAnimationFrame(() => fly(inArea));
		return true;
	}
	async function tidyUp() {
		const before = new Map(placed.map((one) => [one.id, JSON.stringify(one.box)]));
		const list = tidy(placed).filter((one) => before.get(one.id) !== JSON.stringify(one.box));
		if (list.length && (await move(list, 'Tidied up.'))) requestAnimationFrame(() => board?.show(area, false, highlighted));
	}
	async function edit(values: Record<string, string>) {
		const name = (values.why || values.line || pin!.name).trim().split('\n')[0]!.slice(0, 80);
		if (await saved.change('pins', [{ id: pin!.id, revision: pin!.revision, name, values }], 'Saved.')) opened = '';
	}
	function nudge(x: number, y: number) {
		const one = placed.find(({ id }) => id === opened)!;
		return moved([{ ...one, box: { ...one.box, x: one.box.x + x, y: one.box.y + y } }]);
	}
	async function remove() {
		const { id, revision } = pin!;
		if (await saved.remove('pins', { id, revision }, 'Removed.')) opened = '';
	}
	function open(id: string) {
		if (mode === 'arrange') return;
		if (mode === 'look') {
			saved.message = '';
			opened = id;
			return;
		}
		const next = new Set(chosen);
		if (!next.delete(id)) next.add(id);
		chosen = next;
	}
	function switchTo(next: typeof mode) {
		mode = next;
		chosen = new Set();
	}
	function fly(name: string) {
		goalId = '';
		area = name;
		board?.show(name);
	}
	function showGoal(id: string) {
		goalId = id;
		area = '';
		board?.show('', false, highlighted);
	}
	async function attach(to: (typeof data.goals)[number]) {
		const pins = [...new Set([...to.pinIds, ...chosen])];
		if (pins.length !== to.pinIds.length && !(await saved.change('goals', [
			{ id: to.id, revision: to.revision, values: { pins } }
		], 'Linked to ' + to.name + '.'))) return;
		linking = false;
		switchTo('look');
		showGoal(to.id);
	}
	const imagesOf = (from: DataTransfer | null) => [...(from?.files ?? [])].filter(({ type }) => type.startsWith('image/'));
	function receive(event: ClipboardEvent | DragEvent) {
		const files = imagesOf('clipboardData' in event ? event.clipboardData : event.dataTransfer);
		if (!files.length || document.querySelector('dialog[open]')) return;
		event.preventDefault();
		adding = files;
	}
	const problem = $derived(saved.batch ? '' : saved.message);
</script>

<svelte:head><title>Board · Life · Sjel</title></svelte:head>
<svelte:window onpaste={receive} ondrop={receive} ondragover={(event) => event.dataTransfer?.types.includes('Files') && event.preventDefault()} />

<div class="stage">
	{#if Loaded && data.pins.length}
		{#key redraw}<Loaded bind:this={board} pins={data.pins} {placed} {area} arranging={mode === 'arrange'} {chosen} {highlighted} onopen={open} onmoved={moved} />{/key}
	{/if}
</div>

<div class="over">
	<div class="title glass"><h1>Life</h1><LifeTabs /></div>
	{#if mode === 'choose' && data.goals.length}
		<button class="button" type="button" disabled={!chosen.size} onclick={() => (linking = true)}>Link to an existing goal</button>
	{:else if goal}
		<div class="goal glass">
			<div>
				<a href="/life/goals/{goal.id}">{goal.name}{goal.by ? ' · ' + goal.by : ''}</a>
				{#if goal.next}<p class="small muted">Next · {goal.next}</p>{/if}
			</div>
			<button class="button quiet" type="button" onclick={() => fly('')}>Show all</button>
		</div>
	{:else if pinAreas.length > 1 || pictured.length}
		<div class="areas" role="group" aria-label="Show an area or goal">
			{#if pictured.length}
				<select class="input" aria-label="Show pins for a goal" onchange={({ currentTarget }) => showGoal(currentTarget.value)}>
					<option value="">Find a goal</option>
					{#each pictured as g (g.id)}<option value={g.id}>{g.name}</option>{/each}
				</select>
			{/if}
			{#each ['', ...pinAreas] as name (name)}<button type="button" class="glass" aria-pressed={area === name} onclick={() => fly(name)}>{name ? upper(name) : 'All'}</button>{/each}
		</div>
	{/if}
	{#if failed}<p class="notice">The board did not load. Open the page again.</p>{/if}
	{#if !data.pins.length}
		<section class="panel empty-board">
			<h2>Nothing here yet</h2>
			<p class="muted">Add a picture, a line or a link that draws you in. One line about why is enough.</p>
		</section>
	{/if}
</div>

<div class="action glass">
	{#if mode === 'arrange'}
		<button type="button" class="button quiet" disabled={saved.busy} onclick={tidyUp}>Tidy up</button>
		<button type="button" class="button primary" onclick={() => switchTo('look')}>Done</button>
	{:else if mode === 'choose'}
		<button type="button" class="button quiet" onclick={() => switchTo('look')}>Cancel</button>
		<button type="button" class="button primary" disabled={!chosen.size} onclick={() => (making = data.pins.filter(({ id }) => chosen.has(id)))}>{chosen.size ? `Make a goal from ${chosen.size}` : 'Tap what belongs together'}</button>
	{:else}
		{#if data.pins.length}
			<button type="button" class="button quiet" onclick={() => switchTo('arrange')}>Arrange</button>
			<button type="button" class="button quiet" onclick={() => switchTo('choose')}>Choose</button>
		{/if}
		<button type="button" class="button primary add" aria-label="Add to the board" onclick={() => (adding = [])}><Icon name="plus" /></button>
	{/if}
</div>

<Notice {saved} />
{#if adding}<AddPin areas={data.areas} {area} files={adding} {add} {problem} onclose={() => (adding = null)} />{/if}
{#if pin}
	<PinSheet {pin} goals={data.goals.filter((g) => g.pinIds.includes(pin.id) || g.cover === pin.id)} areas={data.areas} busy={saved.busy} {problem} save={edit} move={nudge} {remove} makeGoal={() => { making = [pin]; opened = ''; }} onclose={() => (opened = '')} />
{/if}
{#if linking}
	<Sheet title="Link to a goal" onclose={() => (linking = false)}>
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
		<ul class="rows" role="list">
			{#each data.goals as g (g.id)}
				<li><button type="button" class="button quiet" disabled={saved.busy} onclick={() => attach(g)}>{g.name}{g.by ? ' · ' + g.by : ''}</button></li>
			{/each}
		</ul>
	</Sheet>
{/if}
{#if making}<NewGoal pins={making} areas={data.areas} years={data.years} onclose={() => (making = null)} />{/if}

<style>
	.stage {
		position: fixed;
		inset: 0;
	}
	/* Safari on the iPhone paints nothing behind its own bars, so the board fades out before them. */
	@supports (-webkit-touch-callout: none) {
		.stage {
			-webkit-mask-image: linear-gradient(transparent, #000 3.5rem, #000 calc(100% - 3.5rem), transparent);
			mask-image: linear-gradient(transparent, #000 3.5rem, #000 calc(100% - 3.5rem), transparent);
		}
	}
	.over {
		position: relative;
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		justify-items: start;
		gap: 0.625rem;
		pointer-events: none;
	}
	.over > * {
		pointer-events: auto;
	}
	.title {
		display: flex;
		align-items: center;
		gap: 0.875rem;
		max-width: 100%;
		padding: 0.25rem 0.25rem 0.25rem 1.125rem;
		border-radius: 2rem;
		background: var(--glass);
		box-shadow: var(--shadow);
	}
	h1 {
		font-size: 1.25rem;
	}
	.title > :global(nav) {
		margin: 0;
	}
	.areas {
		display: flex;
		gap: 0.5rem;
		width: calc(100% + 2 * var(--gutter));
		margin: -0.75rem calc(-1 * var(--gutter));
		padding: 0.75rem var(--gutter);
		overflow-x: auto;
		scrollbar-width: none;
	}
	.areas select {
		flex: none;
		inline-size: 10rem;
		background-color: var(--glass-strong);
		border-radius: 2rem;
	}
	.goal {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		max-inline-size: min(28rem, 100%);
		padding: 0.375rem 0.375rem 0.375rem 1rem;
		border-radius: 1.5rem;
		background: var(--glass-strong);
	}
	.goal div { min-inline-size: 0; }
	.goal :is(a, p) {
		display: block;
		overflow: hidden;
		white-space: nowrap;
		text-overflow: ellipsis;
	}
	.goal button { flex: none; }
	.areas button {
		flex: none;
		min-height: var(--target);
		padding: 0 1rem;
		border: 0;
		border-radius: 2rem;
		background: var(--glass);
		box-shadow: var(--shine), var(--edge);
		font-size: 0.9375rem;
		font-weight: 550;
		cursor: pointer;
	}
	.areas [aria-pressed='true'] {
		background: var(--accent);
		color: var(--on-accent);
	}
	.empty-board {
		display: grid;
		gap: 0.375rem;
		max-width: 26rem;
		margin-top: 1rem;
	}
	.action {
		position: fixed;
		z-index: 4;
		right: var(--gutter);
		bottom: calc(var(--bar) + 0.75rem);
		display: flex;
		align-items: center;
		gap: 0.25rem;
		padding: 0.375rem;
		border-radius: 2rem;
		background: var(--glass);
		box-shadow: var(--shadow);
	}
	.add {
		width: 2.75rem;
		min-height: 2.75rem;
		padding: 0;
		border-radius: 50%;
	}
	/* What the last change did stands above the buttons. */
	:global(main:has(> .stage)) > :global(.notice-bar) {
		bottom: calc(var(--bar) + 5rem);
	}
	@media (width >= 56rem) {
		/* Beside the navigation. */
		.stage {
			left: 15.75rem;
		}
	}
</style>
