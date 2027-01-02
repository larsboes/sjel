<script lang="ts">
	// The map: five layers. Areas, projects and machines keep their name and their place in every state.
	// Parts and running things are only forms at rest, and get names when something is picked.
	import type { Snippet } from 'svelte';
	import type { AtlasIndex } from '#lib/atlas/model.js';
	import type { State } from '#lib/atlas/live.js';
	import { LAYERS, type Entity, type Layer } from '#lib/atlas/types.js';
	import { areaColumns, count, href, machineColumns, up, type Place, type Strip, type View } from '#lib/atlas/view.js';
	import Shape, { isForm } from './Shape.svelte';
	import Thing from './Thing.svelte';

	let { index, place, shown, states }: { index: AtlasIndex; place: Place; shown: View; /** How each thing is now. Empty when the map shows only the plan. */ states: ReadonlyMap<string, State> } = $props();

	const areas = $derived(areaColumns(index));
	const { machines, elsewhere } = $derived(machineColumns(index));

	/** A second click on the selected thing goes one level up. */
	const to = (e: Entity) => {
		if (shown.strong?.id === e.id && !shown.story) return href(up(place, index) ?? {});
		return href({ at: e.id, ...(shown.off ? { off: shown.off.entity.id } : {}) });
	};

	/** What runs on a machine: agents and queues have names at rest, and so has what works or needs a look. The rest are forms. */
	const named = (e: Entity) => e.kind === 'agent' || e.kind === 'queue' || ['failed', 'old', 'running'].includes(states.get(e.id) ?? '');
</script>

{#snippet layer(id: Layer, body: Snippet)}
	{const { label, question } = $derived(LAYERS.find((l) => l.id === id)!)}
	<section class="layer {id}">
		<div class="label">
			<h2>{label}</h2>
			<p>{question}</p>
		</div>
		<div class="body">{@render body()}</div>
	</section>
{/snippet}

{#snippet strips(rows: Strip[])}
	{#each rows as row (row.id)}
		{const owner = $derived(index.get(row.id)!)}
		<div class="strip">
			<h3><a href={to(owner)}>{row.title}</a></h3>
			<ul>
				{#each row.items as e (e.id)}
					<li><Thing entity={e} {shown} state={states.get(e.id)} href={to(e)} shape /></li>
				{/each}
			</ul>
		</div>
	{:else}
		<p class="none">Nothing listed yet.</p>
	{/each}
{/snippet}

{#snippet why()}
	<ul class="columns">
		{#each areas as { area } (area?.id)}
			<li>
				{#if area}
					<Thing entity={area} {shown} state={states.get(area.id)} href={to(area)} />
					<p class="line">{area.summary}</p>
				{:else}
					<p class="loose">Not sorted yet</p>
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

{#snippet projects()}
	<div class="columns">
		{#each areas as { area, projects } (area?.id)}
			<div class="column">
				<!-- The layer above has the areas. A phone shows them here instead. -->
				<h3 class="narrow">{#if area}<a href={to(area)}>{area.name}</a>{:else}Not sorted yet{/if}</h3>
				<ul>
					{#each projects as e (e.id)}
						<li><Thing entity={e} {shown} state={states.get(e.id)} href={to(e)} /></li>
					{/each}
				</ul>
			</div>
		{/each}
	</div>
{/snippet}

{#snippet parts()}
	{#if shown.parts}
		{@render strips(shown.parts)}
	{:else}
		<div class="columns">
			{#each areas as { area, projects } (area?.id)}
				{const sizes = $derived(projects.map((e) => ({ e, n: index.counts(e.id).parts })).filter(({ n }) => n))}
				<div class="forms">
					{#each sizes as { e, n } (e.id)}
						<span class="group" title="{e.name}: {count(n, 'part')}">
							{#each { length: n }, i (i)}<Shape form="part" />{/each}
						</span>
					{/each}
					{#if sizes.length}<span class="visually-hidden">{count(sizes.reduce((sum, { n }) => sum + n, 0), 'part')}</span>{/if}
				</div>
			{/each}
		</div>
	{/if}
{/snippet}

{#snippet running()}
	{#if shown.running}
		{@render strips(shown.running)}
	{:else}
		<div class="columns">
			{#each machines as machine (machine.id)}
				{const things = $derived(index.runsHere(machine.id).filter((e) => e.layer === 'run'))}
				{const rest = $derived(things.filter((e) => !named(e)))}
				<div class="column">
					<ul aria-label="On {machine.name}">
						{#each things.filter(named) as e (e.id)}
							<li><Thing entity={e} {shown} state={states.get(e.id)} href={to(e)} shape /></li>
						{/each}
					</ul>
					{#if rest.length}
						<div class="forms">
							<span class="group" title={rest.map((e) => e.name).join(', ')}>
								{#each rest as e (e.id)}{#if isForm(e.kind)}<span class={states.has(e.id) ? `state-${states.get(e.id)}` : undefined}><Shape form={e.kind} /></span>{/if}{/each}
							</span>
							<span class="visually-hidden">{count(rest.length, 'other thing')}</span>
						</div>
					{/if}
				</div>
			{/each}
		</div>
	{/if}
{/snippet}

{#snippet places()}
	<ul class="columns">
		{#each machines as e (e.id)}
			<li>
				<Thing entity={e} {shown} state={states.get(e.id)} href={to(e)} />
				{#if shown.off?.entity.id !== e.id}<p class="line">{e.summary}</p>{/if}
			</li>
		{/each}
	</ul>
	{#if elsewhere.length}
		<div class="strip elsewhere">
			<h3>Elsewhere</h3>
			<ul>
				{#each elsewhere as e (e.id)}
					<li><Thing entity={e} {shown} state={states.get(e.id)} href={to(e)} /></li>
				{/each}
			</ul>
		</div>
	{/if}
{/snippet}

<section class="ground" id="atlas-map" aria-label="Map" data-mode={shown.mode}>
	<div class="slab">
		{@render layer('why', why)}
		{@render layer('project', projects)}
		{@render layer('part', parts)}
	</div>
	<div class="slab">
		{@render layer('run', running)}
		{@render layer('machine', places)}
	</div>
</section>

<style>
	.ground {
		display: grid;
		gap: 1.25rem;
		align-content: start;
		min-width: 0;
	}

	.slab {
		border-radius: var(--radius);
		box-shadow: var(--raise);
		overflow: clip;
	}

	ul {
		list-style: none;
		margin: 0;
		padding: 0;
	}

	.layer {
		padding: 0.8rem 1rem;
		background: var(--depth);
	}

	.layer + .layer {
		border-top: 1px solid var(--line);
	}

	/* Each layer lies a little deeper than the one above it. */
	.why {
		--depth: var(--card);
	}
	.project {
		--depth: color-mix(in oklab, var(--card), var(--accent-soft) 12%);
	}
	.part {
		--depth: color-mix(in oklab, var(--card), var(--accent-soft) 24%);
	}
	.run {
		--depth: color-mix(in oklab, var(--card), var(--accent-soft) 36%);
	}
	.machine {
		--depth: color-mix(in oklab, var(--card), var(--accent-soft) 48%);
	}

	.label {
		margin-bottom: 0.35rem;
	}

	.label h2 {
		margin: 0;
		font-size: 0.8125rem;
		letter-spacing: 0;
		line-height: 1.35;
	}

	.label p {
		display: none;
		margin: 0;
		font-size: 0.75rem;
		line-height: 1.35;
		color: var(--muted);
	}

	.columns li + li {
		margin-top: 1px;
	}

	ul.columns li + li {
		margin-top: 0;
	}

	.columns {
		display: grid;
		grid-auto-flow: column;
		grid-auto-columns: minmax(0, 1fr);
		gap: 0.5rem 0.4rem;
	}

	/* The text of a column and the names below each other start at the same edge. */
	.body {
		margin-inline: -0.55rem;
	}

	.line,
	.loose,
	.none {
		margin: 0;
		padding-inline: 0.6rem;
		font-size: 0.75rem;
		line-height: 1.4;
		color: var(--muted);
	}

	.loose {
		padding-block: 0.4rem;
		font-size: 0.8125rem;
	}

	.none {
		padding-block: 0.35rem;
	}

	.why :global(.thing),
	.machine .columns :global(.thing) {
		width: fit-content;
		max-width: 100%;
		font-size: 0.9375rem;
		font-weight: 600;
	}

	.forms {
		display: flex;
		flex-wrap: wrap;
		gap: 0.4rem 0.7rem;
		padding: 0.35rem 0.6rem;
		color: var(--form);
	}

	.group {
		display: inline-flex;
		flex-wrap: wrap;
		gap: 0.25rem;
	}

	.group > span {
		display: inline-flex;
	}

	.part .group :global(svg) {
		width: 0.5rem;
		height: 0.5rem;
	}

	.strip {
		display: grid;
		grid-template-columns: 7.5rem minmax(0, 1fr);
		gap: 0.25rem 0.5rem;
		padding-inline-start: 0.6rem;
	}

	.strip + .strip,
	.columns + .strip {
		margin-top: 0.55rem;
	}

	.strip h3 {
		margin: 0;
		padding-block: 0.4rem;
		font-size: 0.75rem;
		font-weight: 400;
		letter-spacing: 0;
		line-height: 1.3;
		color: var(--muted);
	}

	.strip h3 a:not(:hover) {
		text-decoration: none;
	}

	.strip ul {
		display: flex;
		flex-wrap: wrap;
		gap: 0.3rem 0.35rem;
	}

	.elsewhere ul {
		gap: 0 0.1rem;
	}

	.narrow {
		display: none;
	}

	@container atlas (width >= 75rem) {
		.layer {
			display: grid;
			grid-template-columns: var(--label) minmax(0, 1fr);
			padding-inline: 1.25rem 1rem;
		}

		.label {
			margin: 0;
			padding: 0.32rem 0.75rem 0 0;
		}

		.label p {
			display: block;
		}
	}

	@container atlas (width < 55rem) {
		/* A narrow page shows one column: at rest the areas with their projects and the machines, and after a tap
		   only what belongs to the picked thing, still in the order of the layers. */
		.why,
		[data-mode='rest'] .part,
		[data-mode='rest'] .run {
			display: none;
		}

		.columns {
			grid-auto-flow: row;
		}

		.narrow {
			display: block;
			margin: 0.5rem 0.6rem 0.2rem;
			font-size: 1.0625rem;
			letter-spacing: -0.01em;
		}

		.narrow a {
			text-decoration: none;
		}

		.line {
			font-size: 0.875rem;
		}

		.strip {
			grid-template-columns: minmax(0, 1fr);
		}

		.strip h3 {
			font-size: 0.875rem;
			padding-block: 0.2rem 0;
		}

		.ground:not([data-mode='rest']) {
			.columns > :not(:has(.lit)),
			li:not(:has(.lit)),
			.elsewhere:not(:has(.lit)),
			.layer:not(.part, .run):not(:has(.lit)) {
				display: none;
			}
		}
	}

	@media (prefers-contrast: more) {
		.slab {
			border-color: var(--muted);
		}
	}
</style>
