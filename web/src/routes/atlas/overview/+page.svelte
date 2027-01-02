<script lang="ts">
	// Everything in one picture: what runs where, what flows between it, and the home of each kind of data.
	import { onMount, tick } from 'svelte';
	import { afterNavigate } from '$app/navigation';
	import { page } from '$app/state';
	import { around } from '#lib/atlas/data.js';
	import { inState, STATES, statesOf, type Fact } from '#lib/atlas/live.js';
	import { AtlasIndex } from '#lib/atlas/model.js';
	import { chartOf, picture, stateOf, type Line } from '#lib/atlas/overview.js';
	import type { DataKind } from '#lib/atlas/types.js';
	import { href as layerHref } from '#lib/atlas/view.js';
	import { Watch } from '#lib/atlas/watch.svelte.js';
	import { connection } from '#lib/memory/browser.svelte.js';
	import { formatAge, formatClock } from '#lib/overview-time.js';
	import { counted } from '#lib/ui/text.js';
	import Diagram from '../data/Diagram.svelte';
	import Few from '../Few.svelte';
	import Shape from '../Shape.svelte';

	let { data } = $props();

	const index = $derived(new AtlasIndex(data.atlas));
	const shown = $derived(picture(index, data.atlas.overview ?? { columns: [], data: [] }));
	const chart = $derived(chartOf(shown));
	const byId = $derived(new Map(shown.boxes.map((box) => [box.id, box])));
	const asked = $derived(page.url.searchParams.get('at'));
	const at = $derived(byId.get(asked ?? '') ?? null);
	const near = $derived(at ? around(chart, at.id).near : null);
	const out = $derived(shown.lines.filter((line) => line.from === at?.id));
	const back = $derived(shown.lines.filter((line) => line.to === at?.id));

	const watch = new Watch(() => data.live);
	onMount(() => watch.start());
	const live = $derived(watch.measured);
	const states = $derived(statesOf(index, live));
	const lost = $derived(watch.lost || connection.lostAt !== null);
	const attention = $derived(inState(index, live, ['failed', 'old']));

	const kinds = $derived(data.atlas.overview?.data ?? []);
	const moving = $derived(kinds.filter(({ from }) => from));
	const settled = $derived(kinds.filter(({ from }) => !from));
	const homeOf = (id: string) => shown.boxes.find((box) => box.things.some((thing) => thing.id === id))!;
	const homes = $derived(shown.boxes.map((box) => ({ box, kinds: box.holds.filter(({ from }) => !from) })).filter((one) => one.kinds.length));
	const silent = $derived(inState(index, live, ['unknown']).length);
	const address = (id: string | null) => (id ? `/atlas/overview?at=${id}` : '/atlas/overview');
	const rows = (kind: DataKind) => kind.tables.reduce((sum, table) => sum + (data.rows[table] ?? 0), 0);

	let heading = $state<HTMLElement>();
	// The answer stands above the picture on a phone, so a choice moves there.
	afterNavigate(async ({ from, to }) => {
		if (!at || from?.url.pathname !== to?.url.pathname) return;
		await tick();
		heading?.focus({ preventScroll: true });
		heading?.scrollIntoView({ block: 'nearest' });
	});
</script>

<svelte:head><title>{at ? `${at.name} · ` : ''}Overview · Atlas · Sjel</title></svelte:head>

{#snippet head(group: string)}
	{const machine = $derived(shown.columns.find(({ title }) => title === group)?.machine)}
	{const fact = $derived(machine && live?.facts[machine.id]?.[0])}
	<span class={['machine', fact && 'state-' + fact.state]}>{#if fact}<Shape form={fact.state} /> {fact.text}{/if}</span>
{/snippet}

{#snippet more(id: string)}
	{const box = $derived(byId.get(id)!)}
	{const state = $derived(stateOf(box, states))}
	{#if state}&nbsp;<span class={['mark', 'state-' + state]}><Shape form={state} /><span class="visually-hidden">, {STATES[state]}</span></span>{/if}
	{#if box.holds.length}<span class="holds">{box.holds.map(({ name }) => name).join(', ')}</span>{/if}
{/snippet}

{#snippet said({ state, text, at: time }: Fact, name = '')}
	<p class={['fact', 'state-' + state]}>
		<Shape form={state} />
		<span>{#if name}{name}: {/if}<strong>{STATES[state]}</strong> {text}{#if time}{' '}<span class="muted">{formatAge(time, live!.at)}</span>{/if}</span>
	</p>
{/snippet}

{#snippet flows(title: string, list: Line[], end: 'from' | 'to')}
	{#if list.length}
		<h3>{title}</h3>
		<ul role="list" data-sveltekit-reset="false">
			{#each list as line (line.from + line.to + line.moving)}
				<li><a href={address(line[end])}>{byId.get(line[end])!.name}</a> <span class="muted small">{line.texts.join(', ')}</span></li>
			{/each}
		</ul>
	{/if}
{/snippet}

{#snippet named(one: DataKind)}{#if one.page}<a href={one.page}>{one.name}</a>{:else}{one.name}{/if}{#if rows(one)}&nbsp;<span class="muted small number">{rows(one)}</span>{/if}{/snippet}

<div class="page" data-wide>
	<header>
		<p class="small"><a href="/atlas">Atlas</a></p>
		<h1>Overview</h1>
		{#if live}
			<p class={['muted', { late: lost }]}>{lost ? `No connection. This is from ${formatClock(live.at)}.` : `${formatClock(live.at)} · ${counted(Object.keys(live.facts).length, 'thing')} measured`}{#if silent}, {silent} silent{/if}</p>
		{/if}
	</header>

	{#if data.state !== 'ok' || !data.atlas.overview}
		<p class="notice">{data.state === 'unreadable' ? 'This app cannot read the atlas from the Mac.' : 'The Mac has not sent an overview yet.'}</p>
	{:else}
		{#if asked && !at}<p class="notice">There is no box with this name.</p>{/if}
		<div class="board">
			<aside aria-label="Details">
				{#if at}
					<h2 tabindex="-1" bind:this={heading}>{at.name}</h2>
					<p class="muted small">{at.column}</p>
					<p>{at.summary}</p>
					{#each at.things as thing (thing.id)}
						{#each live?.facts[thing.id] ?? [] as fact, i (i)}{@render said(fact, at.things.length > 1 ? thing.name : '')}{/each}
					{/each}
					{#if at.holds.length || at.expects.length}
						<h3>Data</h3>
						<ul role="list">
							{#each at.holds as one (one.name)}
								<li>{@render named(one)}{#if one.from}{' '}<span class="muted small">moves to {index.get(one.home)!.name}</span>{/if}</li>
							{/each}
							{#each at.expects as one (one.name)}
								<li class="muted">{one.name} <span class="small">will come from {index.get(one.from)!.name}</span></li>
							{/each}
						</ul>
					{/if}
					{@render flows('Goes to', out, 'to')}
					{@render flows('Comes from', back, 'from')}
					<h3>{at.things.length > 1 ? 'Inside' : 'More'}</h3>
					<ul role="list">
						{#each at.things as thing (thing.id)}
							<li><a href={layerHref({ at: thing.id })}>{at.things.length > 1 ? thing.name : 'All connections and parts'}</a>{#if at.things.length > 1}{' '}<span class="muted small">{thing.summary}</span>{/if}</li>
						{/each}
					</ul>
					<p><a href={address(null)} data-sveltekit-reset="false">Show everything</a></p>
				{:else}
					<h2>{attention.length ? 'Needs a look' : live ? 'Nothing needs you' : 'Pick a box'}</h2>
					{#if attention.length}
						{#snippet row({ entity, fact }: (typeof attention)[number])}<a href={layerHref({ at: entity.id })}>{entity.name}</a> <span class="muted small">{fact.text}</span>{/snippet}
						<Few items={attention} first={6} {row} />
					{/if}
					{#if moving.length}
						<h3>Still moving</h3>
						<p>{settled.length} of {counted(kinds.length, 'kind')} of data are home. <a href="#data">See what is left</a></p>
					{/if}
					{#if live?.unmapped.length}
						<h3>Runs, but is not on the map</h3>
						<p class="muted small">{live.unmapped.map(({ name }) => name).join(', ')}</p>
					{/if}
				{/if}
			</aside>
			<Diagram {chart} at={at?.id ?? null} {near} href={address} {head} {more} />
		</div>

		<section id="data" aria-labelledby="data-title">
			<h2 id="data-title">Where each kind of data lives</h2>
			{#if moving.length}
				<h3>Still moving <span class="count">{moving.length}</span></h3>
				<ul class="kinds" role="list" data-sveltekit-reset="false">
					{#each moving as one (one.name)}
						<li>
							<span class="what">{@render named(one)}</span>
							<span>
								<a href={address(homeOf(one.from!).id)}>{homeOf(one.from!).name}</a> <span aria-hidden="true">→</span><span class="visually-hidden">moves to</span>
								<a href={address(homeOf(one.home).id)}>{homeOf(one.home).name}</a>
							</span>
							<span class="muted small">{one.next}</span>
						</li>
					{/each}
				</ul>
			{/if}
			<h3>Home <span class="count">{settled.length}</span></h3>
			<ul class="kinds homes" role="list">
				{#each homes as { box, kinds: own } (box.id)}
					<li>
						<span class="what" data-sveltekit-reset="false"><a href={address(box.id)}>{box.name}</a></span>
						<span>{#each own as one, i (one.name)}{i ? ', ' : ''}{@render named(one)}{/each}</span>
					</li>
				{/each}
			</ul>
		</section>
	{/if}
</div>

<style>
	.page,
	.board {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.75rem;
	}

	.page :global(.state-failed) {
		--state: var(--danger);
	}
	.page :global(.state-old) {
		--state: var(--warn);
	}
	.page :global(:is(.state-running, .state-ok)) {
		--state: var(--accent);
	}
	.page :global(:is(.state-unknown, .state-off)) {
		--state: var(--muted);
	}
	.page :global([class*='state-'] svg) {
		display: inline;
		color: var(--state);
	}

	.machine {
		display: block;
		min-height: 1.25rem;
		font-size: 0.8125rem;
		font-weight: 400;
	}

	.holds {
		display: block;
		font-size: 0.8125rem;
		font-weight: 400;
		color: var(--muted);
	}

	.fact {
		display: flex;
		align-items: baseline;
		gap: 0.5rem;
	}

	.late {
		color: var(--warn);
	}

	aside {
		min-width: 0;
	}
	aside p {
		margin-top: 0.5rem;
	}
	aside h2 {
		font-size: 1.25rem;
	}
	aside h2:not(:focus-visible) {
		outline: none;
	}
	h3 {
		margin: 1.25rem 0 0.25rem;
		font-size: 0.875rem;
	}
	aside li {
		padding-block: 0.25rem;
	}

	.kinds li {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0 1rem;
		padding-block: 0.625rem;
		border-top: 1px solid var(--line);
	}
	.what {
		font-weight: 550;
	}

	@media (pointer: coarse) {
		aside li a,
		.kinds a {
			display: inline-block;
			padding-block: 0.625rem;
		}
	}
	@media (width < 56rem) {
		.machine:empty {
			display: none;
		}
	}
	@media (width >= 48rem) {
		.kinds li {
			grid-template-columns: 14rem 18rem minmax(0, 1fr);
			align-items: baseline;
		}
		.kinds.homes li {
			grid-template-columns: 14rem minmax(0, 1fr);
		}
	}
	@media (width >= 75rem) {
		.board {
			grid-template-columns: minmax(0, 1fr) 18rem;
			align-items: start;
		}
		aside {
			grid-area: 1 / 2;
		}
	}
</style>
