<script lang="ts">
	import type { Source } from '#lib/server/explore/sources.js';
	import type { ExploreNode } from '../types.js';
	import { GROUPS, usual, type Content, type LayerId, type World } from './layers.js';

	let { contents, world, on, sources, people, busy, dark, year, onlayer, onpreset, onselect, onclose }: {
		contents: Content[];
		world: World;
		on: Set<LayerId>;
		sources: Source[];
		/** The people are here. Before that, their layers have no count. */
		people: boolean;
		busy: boolean;
		dark: boolean;
		year: string;
		onlayer: (id: LayerId, shown: boolean) => void;
		onpreset: (next: Set<LayerId>) => void;
		onselect: (id: string) => void;
		onclose: () => void;
	} = $props();

	let open = $state('');
	const films = $derived(sources.find((source) => source.name === 'films'));
	const groups = $derived(GROUPS.map((group) => ({ ...group, rows: contents.filter(({ layer }) => layer.group === group.id) })));
	const STATES: Record<Source['state'], string> = { ok: '', old: 'old', missing: 'no data yet', unreadable: 'cannot be read' };
	/** Only what is not live has an age. */
	function age({ layer }: Content): { text: string; bad: boolean } | null {
		if (layer.source !== 'films' || !films) return null;
		return { text: films.state === 'ok' ? `Index from ${films.age}` : `Index: ${STATES[films.state]}`, bad: films.state !== 'ok' };
	}
	const freshness = $derived(sources.some((source) => source.state !== 'ok') ? 'Some are old' : 'All fresh');
</script>

{#snippet row(content: Content)}
	{const { layer, records, missing } = $derived(content)}
	{const hidden = $derived(layer.source === 'people' && !people)}
	{const info = $derived(age(content))}
	<div class="layer">
		<label class="name">
			<input type="checkbox" role="switch" checked={on.has(layer.id)} disabled={hidden && busy} onchange={(event) => onlayer(layer.id, event.currentTarget.checked)} />
			<span class={['swatch', layer.look]} style:--hue={layer.colour[Number(dark)]}><svg viewBox="0 0 24 24" aria-hidden="true"><path d={layer.icon} /></svg></span>
			<span class="text">
				{layer.label}
				{#if info}<small class={{ bad: info.bad }}>{info.text}</small>{/if}
				{#if layer.tally}<small>{layer.tally(world)}</small>{/if}
				{#if layer.none && !records.length}<small>{layer.none}</small>{/if}
			</span>
			{#if !hidden}<span class="number count">{records.length}</span>{/if}
			<span class="toggle" aria-hidden="true"><i></i></span>
		</label>
		{#if missing.length && !hidden}
			<button class="missing" aria-expanded={open === layer.id} onclick={() => (open = open === layer.id ? '' : layer.id)}>{missing.length} without a position</button>
			{#if open === layer.id}
				<ul>{#each missing as record (record.id)}{@render lost(record)}{/each}</ul>
			{/if}
		{/if}
	</div>
{/snippet}
{#snippet lost(record: ExploreNode)}
	<li><button onclick={() => onselect(record.id)}>{record.label}<small>{record.start ?? record.detail}</small></button></li>
{/snippet}

<div class="head">
	<h2>Layers{#if year}<span class="count"> · {year}</span>{/if}</h2>
	<button class="button icon" aria-label="Close the layers" onclick={onclose}><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg></button>
</div>
<div class="presets" role="group" aria-label="Quick layer sets">
	<button type="button" class="chip" onclick={() => onpreset(usual())}>Default</button>
	<button type="button" class="chip" onclick={() => onpreset(new Set<LayerId>(['trips', 'plans', 'visits', 'films']))}>Journeys</button>
	<button type="button" class="chip" onclick={() => onpreset(new Set<LayerId>(['places', 'stays', 'go', 'maybe']))}>Explore</button>
</div>
<div class="scroll">
	{#each groups as { id, question, rows } (id)}
		{const activeInGroup = $derived(rows.filter(({ layer }) => on.has(layer.id)).length)}
		<section aria-label={question}>
			<h3 class="group-head"><span>{question}</span><span class="number">{activeInGroup}/{rows.length}</span></h3>
			{#each rows as content (content.layer.id)}{@render row(content)}{/each}
			{#if id === 'sleep'}
				<p class="note">{people ? 'People go away when you leave this page.' : 'People load only when you switch them on.'}</p>
			{/if}
		</section>
	{/each}
	<details>
		<summary>Where does it come from?<small>{freshness}</small></summary>
		<p class="note">Trips, places, events and people are live records of this app. The rest are copies from the Mac.</p>
		<ul class="sources">
			{#each sources as { name, label, count, unit, state, age: old, time, href } (name)}
				<li title={time || undefined}>
					<i class={state} aria-hidden="true"></i>
					<span class="text">{#if href}<a {href}>{label}</a>{:else}{label}{/if}<small>{[old, STATES[state]].filter(Boolean).join(' · ')}</small></span>
					{#if count !== null}<span class="number muted">{count} {unit}</span>{/if}
				</li>
			{/each}
		</ul>
	</details>
</div>

<style>
	.head {
		display: flex;
		align-items: center;
		justify-content: space-between;
		padding: 0.5rem 0.5rem 0 1.125rem;
	}
	.count {
		color: var(--muted);
		font-weight: 500;
	}
	.scroll {
		min-height: 0;
		padding: 0 1.125rem 1rem;
		overflow-y: auto;
		overscroll-behavior: contain;
		scrollbar-width: thin;
	}
	section + section,
	details {
		margin-top: 0.75rem;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
	}
	h3 {
		padding: 0.125rem 0 0.25rem;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 600;
	}
	.name {
		position: relative;
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: 2.5rem;
		margin: 0 -0.625rem;
		padding: 0.25rem 0.625rem;
		border-radius: 1rem;
		cursor: pointer;
	}
	@media (pointer: coarse) {
		.name {
			min-height: 2.75rem;
		}
	}
	@media (hover: hover) {
		.name:hover {
			background: var(--fill);
		}
	}
	/* The coloured mark is the switch. The input covers the row. */
	input {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.name:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: -2px;
	}
	.swatch {
		flex: none;
		display: grid;
		place-items: center;
		width: 1.75rem;
		height: 1.75rem;
		border: 1.75px solid var(--hue);
		border-radius: 50%;
		background: var(--hue);
		color: light-dark(#ffffff, #0b1b20);
		transition:
			background-color var(--quick),
			border-color var(--quick);
	}
	.swatch:is(.dashed, .faint) {
		background: none;
		color: var(--hue);
	}
	.swatch.dashed {
		border-style: dashed;
	}
	.name:not(:has(:checked)) .swatch {
		border-color: transparent;
		background: var(--fill-strong);
		color: var(--muted);
	}
	.name:not(:has(:checked)) .text {
		color: var(--muted);
	}
	svg {
		width: 0.9375rem;
		height: 0.9375rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 2.1;
		stroke-linecap: round;
		stroke-linejoin: round;
	}
	.head svg {
		width: 1.25rem;
		height: 1.25rem;
	}
	.text {
		flex: 1;
		min-width: 0;
		font-size: 0.9375rem;
		font-weight: 540;
		line-height: 1.3;
	}
	small {
		display: block;
		color: var(--muted);
		font-size: 0.78rem;
		font-weight: 420;
	}
	.bad {
		color: var(--warn);
	}
	.missing {
		display: flex;
		align-items: center;
		min-height: 1.5rem;
		margin: -0.5rem 0 0.25rem 2.5rem;
		padding: 0;
		border: 0;
		background: none;
		color: var(--accent);
		font-size: 0.78rem;
		cursor: pointer;
	}
	@media (pointer: coarse) {
		.missing {
			min-height: 2.75rem;
		}
	}
	ul {
		display: grid;
	}
	.layer ul {
		margin: 0 0 0.5rem 2.5rem;
	}
	li button {
		width: 100%;
		min-height: 2.5rem;
		padding: 0.25rem 0;
		border: 0;
		background: none;
		font-size: 0.875rem;
		text-align: left;
		cursor: pointer;
	}
	.note {
		margin-top: 0.25rem;
		color: var(--muted);
		font-size: 0.78rem;
	}
	summary {
		display: flex;
		align-items: center;
		min-height: 2.5rem;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 600;
		cursor: pointer;
	}
	summary small {
		margin-left: auto;
	}
	.sources li {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: 2.75rem;
	}
	.sources i {
		flex: none;
		width: 0.5rem;
		height: 0.5rem;
		margin: 0 0.5625rem;
		border-radius: 50%;
		background: light-dark(#3c8f6b, #7fd6ab);
	}
	.sources i:is(.old, .unreadable) {
		background: var(--warn);
	}
	.sources i.missing {
		background: none;
		border: 1.5px solid var(--muted);
	}
	.sources .number {
		font-size: 0.8125rem;
	}
	.presets {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		padding: 0.375rem 1.125rem 0.625rem;
	}
	.presets .chip {
		min-height: 2rem;
		padding: 0.25rem 0.65rem;
		font-size: 0.8125rem;
	}
	.group-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}
	.toggle {
		flex: none;
		display: flex;
		align-items: center;
		width: 2rem;
		height: 1.2rem;
		padding: 0.125rem;
		border-radius: 1rem;
		background: var(--fill-strong);
		transition: background-color var(--quick);
	}
	.toggle i {
		width: 0.95rem;
		height: 0.95rem;
		border-radius: 50%;
		background: light-dark(#ffffff, #dce8e9);
		box-shadow: 0 1px 2px rgba(0, 0, 0, 0.2);
		transition: translate var(--quick);
	}
	.name:has(:checked) .toggle {
		background: var(--accent);
	}
	.name:has(:checked) .toggle i {
		translate: 0.8rem 0;
	}
	.name .count {
		font-size: 0.8125rem;
	}
</style>
