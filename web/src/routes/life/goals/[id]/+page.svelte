<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import { formatEur } from '#lib/finance-format.js';
	import { ZONE } from '#lib/overview-time.js';
	import { localTime } from '#lib/trips/time.js';
	import { LIFE_COPY } from '#lib/life/offline.js';
	import { keepCopy } from '#lib/trips/ui/offline.js';
	import Notice from '#lib/life/Notice.svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { Saved, upper } from '#lib/life/saved.svelte.js';
	import Steps from '#lib/life/Steps.svelte';
	import When from '#lib/life/When.svelte';
	import RecordForm from '#lib/records/RecordForm.svelte';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';

	let { data } = $props();
	const saved = new Saved();
	const goal = $derived(data.goal);
	$effect(() => {
		void data;
		keepCopy(LIFE_COPY);
	});
	const mine = $derived(goal.pinIds.map((id) => data.pins.find((pin) => pin.id === id)).filter((pin) => !!pin));
	const today = localTime(Date.now(), ZONE).date;
	const lateSteps = $derived(goal.steps.filter((s) => !s.done && s.due && s.due < today).length);
	const nextDated = $derived(goal.steps.find((s) => !s.done && s.due)?.due ?? '');
	const threadStages = $derived(
		[
			mine.length ? { label: `Pins ${mine.length}`, href: `/life/board?goal=${encodeURIComponent(goal.id)}` } : null,
			data.projects.length ? { label: `Projects ${data.projects.length}`, href: data.projects[0]!.href } : null,
			goal.steps.length
				? {
						label: `Steps ${goal.steps.filter((s) => !s.done).length}/${goal.steps.length}${lateSteps ? ` · ${lateSteps} late` : ''}`,
						href: '#goal-steps'
					}
				: null,
			nextDated ? { label: nextDated, href: `/calendar?view=week&date=${nextDated}` } : null,
			data.links.length ? { label: `Linked ${data.links.length}`, href: '#goal-links' } : null,
			goal.target ? { label: 'Funding', href: '/finance/investments#funding' } : null
		].filter((s): s is { label: string; href: string } => s !== null)
	);
	let form = $state<ReturnType<typeof RecordForm>>();
	let sheet = $state<'' | 'pins' | 'links' | 'swap'>('');
	let shownPin = $state('');
	const pin = $derived(mine.find(({ id }) => id === shownPin));
	let step = $state('');
	let address = $state('');

	const set = (values: Record<string, unknown>, done: string) => saved.change('goals', [{ id: goal.id, revision: goal.revision, values }], done);
	function focus() {
		if (goal.focus) return set({ focus: 'no' }, 'Out of focus.');
		if (data.focused.length < 3) return set({ focus: 'yes' }, 'In focus.');
		sheet = 'swap';
	}
	const swap = (other: { id: string; revision: string }) => {
		sheet = '';
		return saved.change('goals', [{ id: goal.id, revision: goal.revision, values: { focus: 'yes' } }, { id: other.id, revision: other.revision, values: { focus: 'no' } }], 'In focus.');
	};
	let stepId = crypto.randomUUID();
	async function addStep(event: SubmitEvent) {
		event.preventDefault();
		if (!step.trim() || !(await saved.add('tasks', { id: stepId, name: step.trim(), values: { goal: goal.id } }, 'Added.'))) return;
		step = '';
		stepId = crypto.randomUUID();
	}
	function togglePin(id: string) {
		const removing = goal.pinIds.includes(id);
		const pins = removing ? goal.pinIds.filter((one) => one !== id) : [...goal.pinIds, id];
		return set({ pins, ...(removing && goal.cover === id ? { cover: '' } : {}) }, 'Saved.');
	}
	const hrefs = $derived(data.links.map(({ href }) => href));
	let search = $state('');
	const groups = $derived.by(() => {
		const query = search.trim().toLowerCase();
		const chosen = new Set(hrefs);
		return [{ title: 'Chosen', pages: data.links }, ...data.groups.map(({ title, pages }) => ({
			title, pages: pages.filter((p) => !chosen.has(p.href) && (title + ' ' + p.label).toLowerCase().includes(query))
		}))];
	});
	const toggleLink = (href: string) => set({ links: hrefs.includes(href) ? hrefs.filter((one) => one !== href) : [...hrefs, href] }, 'Saved.');
	async function addAddress(event: SubmitEvent) {
		event.preventDefault();
		if (await toggleLink(address.trim())) address = '';
	}
	async function edited(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto('/life', { state: { deleted: { name: result.name, batch: result.batch } } });
		saved.message = result.batch ? 'Saved.' : 'Nothing was different.';
		saved.batch = result.batch;
		await refreshAll();
	}
</script>

<svelte:head><title>{goal.name} · Life · Sjel</title></svelte:head>

<header>
	<div class="picture"><Picture id={goal.picture} large /></div>
	<div class="top">
		<a class="pane round" href="/life" aria-label="Back to Life"><Icon name="left" /></a>
		<div class="top">
			{#if goal.status === 'open'}<button type="button" class="pane pill" aria-pressed={goal.focus} disabled={saved.busy} onclick={focus}><Icon name="star" />{goal.focus ? 'In focus' : 'Focus'}</button>{/if}
			<button type="button" class="pane round" aria-label="Edit" onclick={() => form?.open()}><Icon name="edit" /></button>
		</div>
	</div>
	<div class="pane title">
		{#if goal.area || goal.status !== 'open'}<p class="muted small">{[upper(goal.area), { done: 'Done', dropped: 'Let go' }[goal.status]].filter(Boolean).join(' · ')}</p>{/if}
		<h1>{goal.name}</h1>
	</div>
</header>

<div class="two">
	<div class="column">
		{#if threadStages.length > 1}
			<nav class="thread" aria-label="Goal thread">
				{#each threadStages as stage, i (stage.href + stage.label)}
					{#if i}<span class="muted" aria-hidden="true">→</span>{/if}
					<a class="chip" href={stage.href}>{stage.label}</a>
				{/each}
				<a class="chip" data-sveltekit-reload href="/explore?scope=all&at=goal:{encodeURIComponent(goal.id)}">Graph</a>
			</nav>
		{/if}
		<section class="panel" id="goal-steps">
			<h2>Next steps</h2>
			<Steps steps={goal.steps} {saved} open />
			<form class="add" onsubmit={addStep}>
				<input class="input" aria-label="New step" placeholder="Something you can do this week" maxlength="200" autocomplete="off" enterkeyhint="done" bind:value={step} />
				<button class="button" disabled={saved.busy || !step.trim()}>Add</button>
			</form>
		</section>
		{#if data.projects.length}
			<section class="block">
				<h2>Projects</h2>
				<ul class="rows" role="list">
					{#each data.projects as { name, href, next } (href)}<li class="opens"><a class="name" {href}>{name}</a>{#if next}<p class="small">{next}</p>{/if}</li>{/each}
				</ul>
			</section>
		{/if}
		<section class="panel words">
			<h2>Why</h2>
			{#if goal.why}<p>{goal.why}</p>{:else}<button type="button" class="ask" onclick={() => form?.open()}>Say it in one line</button>{/if}
			<h2>Done when</h2>
			{#if goal.doneWhen}<p>{goal.doneWhen}</p>{:else}<button type="button" class="ask" onclick={() => form?.open()}>What would you see?</button>{/if}
		</section>
	</div>
	<div class="column">
		<section class="block">
			<h2>When</h2>
			<When by={goal.by} years={data.years} disabled={saved.busy} onchange={(year) => set({ by: year === null ? '' : String(year) }, 'Saved.')} />
			{#if goal.status === 'open'}
				<div class="line">
					<button type="button" class="button quiet" onclick={() => form?.open()}>{goal.target ? 'Target · ' + formatEur(goal.target) : 'Add a funding target'}</button>
					{#if goal.target}<a href="/finance/investments#funding">Compare scenarios</a>{/if}
				</div>
			{/if}
		</section>
		<section class="block">
			<div class="line"><h2>From the board</h2>{#if data.pins.length}<button type="button" class="button quiet" onclick={() => (sheet = 'pins')}>Choose</button>{/if}</div>
			{#if mine.length}
				{#if goal.status === 'open'}<a href="/life/board?goal={encodeURIComponent(goal.id)}">Show together on the board</a>{/if}
				<ul class="strip" role="list">
					{#each mine as one (one.id)}
						<li><button type="button" aria-label={one.name} onclick={() => (shownPin = one.id)}>{#if one.picture}<Picture id={one.picture} />{:else}<span>{one.line || one.name}</span>{/if}</button></li>
					{/each}
				</ul>
			{:else}
				<p class="muted">{#if data.pins.length}Nothing chosen yet.{:else}<a href="/life/board">Open the board</a>{/if}</p>
			{/if}
		</section>
		<section class="block" id="goal-links">
			<div class="line"><h2>Belongs to</h2><button type="button" class="button quiet" onclick={() => (sheet = 'links')}>{data.links.length ? 'Change' : 'Add'}</button></div>
			<a data-sveltekit-reload href="/explore?at=goal:{encodeURIComponent(goal.id)}">Connections</a>
			{#if data.links.length}
				<ul class="rows" role="list">{#each data.links as { href, label } (href)}<li class="opens"><a class="name" {href}>{label}</a></li>{/each}</ul>
			{/if}
		</section>
	</div>
</div>

<OntologyTrail context={data.ontology} />

<Notice {saved} />

{#if pin}
	<Sheet title={pin.name} onclose={() => (shownPin = '')}>
		<div class="detail">
			{#if pin.picture}<img src="/api/life/pictures/{pin.picture}" alt={pin.why} loading="lazy" decoding="async" />{/if}
			{#if pin.line}<p>{pin.line}</p>{/if}
			{#if pin.why && pin.why !== pin.name}<p class="muted">{pin.why}</p>{/if}
			<p class="buttons">
				{#if pin.picture && pin.picture !== goal.picture}<button type="button" class="button primary" disabled={saved.busy} onclick={async () => { if (await set({ cover: pin.id }, 'Saved.')) shownPin = ''; }}>Use as main picture</button>{/if}
				<button type="button" class="button" disabled={saved.busy} onclick={async () => { if (await togglePin(pin.id)) shownPin = ''; }}>Take off</button>
			</p>
		</div>
	</Sheet>
{/if}
{#if sheet === 'pins'}
	<Sheet title="From the board" onclose={() => (sheet = '')}>
		<div class="grid">
			{#each data.pins as one (one.id)}
				<label><input type="checkbox" checked={goal.pinIds.includes(one.id)} disabled={saved.busy} aria-label={one.name} onchange={() => togglePin(one.id)} />
					{#if one.picture}<Picture id={one.picture} />{:else}<span class="line-pin">{one.line || one.name}</span>{/if}<span class="mark"><Icon name="check" /></span></label>
			{/each}
		</div>
	</Sheet>
{:else if sheet === 'links'}
	<Sheet title="Belongs to" onclose={() => { sheet = ''; search = ''; }}>
		<div class="field">
			<label for="goal-link-search">Find a record</label>
			<input id="goal-link-search" class="input" type="search" autocomplete="off" bind:value={search} />
		</div>
		<form class="add" onsubmit={addAddress}>
			<input class="input" type="url" aria-label="Web address" placeholder="https://" required bind:value={address} />
			<button class="button" disabled={saved.busy}>Add</button>
		</form>
		{#if saved.message && !saved.batch}<p class="notice" role="alert">{saved.message}</p>{/if}
		{#each groups as { title, pages } (title)}
			{#if pages.length}
				<details open={title === 'Chosen' || !!search.trim() || pages.length <= 8}>
					<summary>{title} ({pages.length})</summary>
					<ul class="choices" role="list">{#each pages as { href, label } (href)}<li><label><input type="checkbox" checked={hrefs.includes(href)} disabled={saved.busy} onchange={() => toggleLink(href)} />{label}</label></li>{/each}</ul>
				</details>
			{/if}
		{/each}
	</Sheet>
{:else if sheet === 'swap'}
	<Sheet title="Three are in focus. Which one waits?" onclose={() => (sheet = '')}>
		<ul class="choices" role="list">
			{#each data.focused as other (other.id)}
				<li><button type="button" class="other" disabled={saved.busy} onclick={() => swap(other)}><span class="thumb"><Picture id={other.picture} /></span>{other.name}</button></li>
			{/each}
		</ul>
	</Sheet>
{/if}
{#key goal.id}<RecordForm bind:this={form} kind="goals" one="goal" form={data.form} record={data.record} saved={edited} />{/key}

<style>
	header {
		position: relative;
		display: flex;
		flex-direction: column;
		justify-content: space-between;
		gap: 4rem;
		min-height: min(24rem, 50svh);
		margin: calc(-1 * (env(safe-area-inset-top) + 1.25rem)) calc(-1 * var(--gutter)) 0;
		padding: calc(env(safe-area-inset-top) + 1rem) var(--gutter) 1rem;
		border-radius: 0 0 2rem 2rem;
	}
	.thread {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.35rem;
	}
	.thread .chip {
		text-decoration: none;
		font-size: 0.85rem;
	}
	.picture {
		position: absolute;
		inset: 0;
		border-radius: inherit;
		view-transition-name: picture;
	}
	.top {
		position: relative;
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 0.5rem;
	}
	.round,
	.pill {
		display: inline-flex;
		align-items: center;
		justify-content: center;
		gap: 0.5rem;
		height: 2.75rem;
		border: 0;
		border-radius: 2rem;
		font-size: 0.9375rem;
		font-weight: 600;
		cursor: pointer;
	}
	.round {
		flex: none;
		width: 2.75rem;
	}
	.pill {
		padding: 0 1rem 0 0.875rem;
		white-space: nowrap;
	}
	.pill[aria-pressed='true'] :global(svg) {
		fill: currentColor;
	}
	.title {
		position: relative;
		max-width: 34rem;
		padding: 0.875rem 1.125rem 1rem;
	}
	h1 {
		font-size: 1.875rem;
		overflow-wrap: anywhere;
	}
	.two,
	.column {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 1.25rem;
	}
	.words {
		display: grid;
		gap: 0.25rem;
	}
	.words h2 + * + h2 {
		margin-top: 0.75rem;
	}
	.words p {
		white-space: pre-line;
	}
	.ask {
		justify-self: start;
		min-height: var(--target);
		padding: 0;
		border: 0;
		background: none;
		color: var(--muted);
		text-align: left;
		cursor: pointer;
	}
	.add {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
	.add .button {
		flex: none;
		min-height: 2.5rem;
	}
	.line {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}
	.strip {
		display: grid;
		grid-auto-flow: column;
		grid-auto-columns: 7.5rem;
		justify-content: start;
		gap: 0.625rem;
		margin: 0 calc(-1 * var(--gutter)) -1rem;
		padding: 0 var(--gutter) 1rem;
		overflow-x: auto;
		scrollbar-width: none;
	}
	.strip button,
	.grid label {
		position: relative;
		display: grid;
		align-content: center;
		width: 100%;
		height: 9.375rem;
		padding: 0.75rem;
		border: 0;
		border-radius: 1.125rem;
		background: var(--card);
		box-shadow: var(--raise);
		font-size: 0.875rem;
		font-weight: 560;
		line-height: 1.3;
		text-align: left;
		overflow: hidden;
		cursor: pointer;
	}
	.detail {
		display: grid;
		gap: 0.75rem;
	}
	.detail img {
		justify-self: center;
		max-width: 100%;
		max-height: 55dvh;
		border-radius: 1.25rem;
	}
	.buttons {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.grid {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(7rem, 1fr));
		gap: 0.625rem;
	}
	.grid input {
		position: absolute;
		opacity: 0;
	}
	.grid label:has(:checked) {
		outline: 3px solid var(--accent);
		outline-offset: -3px;
	}
	.grid label:has(:focus-visible) {
		outline: 3px dashed var(--accent);
		outline-offset: 1px;
	}
	.mark {
		position: absolute;
		top: 0.5rem;
		right: 0.5rem;
		display: none;
		place-items: center;
		width: 1.75rem;
		height: 1.75rem;
		border-radius: 50%;
		background: var(--accent);
		color: var(--on-accent);
	}
	.grid label:has(:checked) .mark {
		display: grid;
	}
	summary {
		cursor: pointer;
		line-height: 3rem;
		color: var(--muted);
		font-weight: 600;
	}
	.choices label,
	.other {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		width: 100%;
		min-height: 2.75rem;
		padding: 0.25rem 0;
		border: 0;
		background: none;
		text-align: left;
		cursor: pointer;
	}
	.choices input {
		flex: none;
		width: 1.25rem;
		height: 1.25rem;
		accent-color: var(--accent);
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	@media (width >= 56rem) {
		header {
			margin: 0;
			padding: 1rem;
			border-radius: 2rem;
		}
		.two {
			grid-template-columns: minmax(0, 3fr) minmax(0, 2fr);
			align-items: start;
		}
	}
</style>
