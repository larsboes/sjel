<script lang="ts">
	import { goto } from '$app/navigation';
	import { euro } from '../../../gear/format.js';
	import { SCAN, summaryOf, tintsOf } from '../../compare.js';
	import type { Piece } from '../../plan.js';
	import { changedIn, troublesOf } from '../../space.js';
	import { when } from '../../when.js';
	import Room3D from './Room3D.svelte';
	import type { PageData } from './$types.js';

	type Layout = { id: string; name: string; pieces: Piece[] };
	let { data, beside }: { data: PageData; beside: Layout } = $props();

	const base = $derived(`/rooms/${encodeURIComponent(data.flat)}/${data.stamp}`);
	const tints = $derived(tintsOf(data.things));
	const sides = $derived(
		([data.layout ?? { id: '', name: SCAN, pieces: data.plan.pieces }, beside] as Layout[]).map((layout) => {
			const changed = changedIn(layout.pieces, data.plan.pieces);
			const troubles = troublesOf(layout.pieces, data.plan, data.space).filter((t) => changed.has(t.id));
			return { ...layout, changed, troubles, wrong: new Set(troubles.map((t) => t.id)), ...summaryOf(layout.pieces, data.plan.pieces, data.things) };
		})
	);
	const address = (id: string) => (id ? `${base}?layout=${id}` : base);

	const rooms = $state<{ setView: Room3D['setView'] }[]>([]);
	let inside = $state(false);
	/** One piece is marked in both rooms, so that its two places are easy to find. */
	let selected = $state('');

	function choose(side: number, id: string) {
		const [left, right] = sides.map((s, i) => (i === side ? id : s.id)) as [string, string];
		void goto(`${base}?${new URLSearchParams({ ...(left && { layout: left }), with: right || 'scan' })}`, { reset: false, replaceState: true });
	}
</script>

<svelte:head><title>Side by side · {data.flat} · Sjel</title></svelte:head>

<div data-wide>
	<p><a class="back" href={address(sides[0]!.id)}>{sides[0]!.id ? sides[0]!.name : data.flat}</a></p>
	<h1>Side by side</h1>
	<p class="muted small">{data.flat}, scan of {when(data.stamp)}</p>
</div>

<div class="rooms">
	{#each sides as side, i (i)}
		<div class="room">
			<select class="input choice" aria-label={i ? 'Second layout' : 'First layout'} value={side.id} onchange={(e) => choose(i, e.currentTarget.value)}>
				<option value="">{SCAN}</option>
				{#each data.layouts as l (l.id)}<option value={l.id}>{l.name}</option>{/each}
			</select>
			<Room3D
				bind:this={rooms[i]}
				bind:inside
				space={data.space}
				pieces={side.pieces}
				{selected}
				changed={side.changed}
				wrong={side.wrong}
				{tints}
				look="model"
				splat=""
				start={null}
				tools={i === 0}
				onselect={(id) => (selected = id)}
				onview={(view) => rooms[1 - i]?.setView(view)}
			/>
		</div>
	{/each}
</div>

<section class="panel block" aria-label="Differences">
	<table>
		<thead>
			<tr>
				<td></td>
				{#each sides as side, i (i)}<th scope="col"><a href={address(side.id)}>{side.name}</a></th>{/each}
			</tr>
		</thead>
		<tbody>
			<tr>
				<th scope="row">Cost</th>
				{#each sides as side, i (i)}
					<td><strong class="number">{euro(side.cost)}</strong>{#if side.unpriced}{' '}<span class="muted small">+ {side.unpriced} without a price</span>{/if}</td>
				{/each}
			</tr>
			{#if sides.some((s) => s.added.length)}
				<tr>
					<th scope="row">Added</th>
					{#each sides as side, i (i)}
						<td>
							<ul role="list">
								{#each side.added as a (a.id)}
									<li>{a.label} <span class="muted small number">{a.owned ? 'owned' : a.price === null ? 'no price' : euro(a.price)}</span></li>
								{:else}<li>—</li>{/each}
							</ul>
						</td>
					{/each}
				</tr>
			{/if}
			{#each [['Moved', 'moved'], ['Put away', 'away']] as const as [label, key] (key)}
				{#if sides.some((s) => s[key])}
					<tr>
						<th scope="row">{label}</th>
						{#each sides as side, i (i)}<td>{side[key] || '—'}</td>{/each}
					</tr>
				{/if}
			{/each}
			{#if sides.some((s) => s.troubles.length)}
				<tr>
					<th scope="row">Does not fit</th>
					{#each sides as side, i (i)}
						<td>
							<ul role="list">
								{#each side.troubles as t (t.id)}<li>{t.label} <span class="warning small">{t.found.join(', ')}</span></li>{:else}<li>—</li>{/each}
							</ul>
						</td>
					{/each}
				</tr>
			{/if}
		</tbody>
	</table>
</section>

<style>
	.back {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	.rooms {
		display: grid;
		gap: 0.75rem;
	}
	.room {
		position: relative;
		min-width: 0;
	}
	/* Both rooms fit on one screen, above each other on a phone. */
	.room > :global(.stage) {
		height: max(15rem, 38dvh);
	}
	@media (width >= 48rem) {
		.rooms {
			grid-template-columns: repeat(2, minmax(0, 1fr));
		}
		.room > :global(.stage) {
			height: max(20rem, 58dvh);
		}
	}
	.choice {
		position: absolute;
		z-index: 1;
		top: 0.75rem;
		left: 0.75rem;
		width: auto;
		max-width: calc(100% - 1.5rem);
		background-color: var(--glass-strong);
		box-shadow: var(--shadow);
	}
	/* A small room has no space for more than its two controls. They share the top edge. */
	@media (width < 48rem) {
		.room :global(.hint) {
			display: none;
		}
		.room :global(.tools) {
			top: 0.75rem;
			bottom: auto;
		}
		.room:first-child .choice {
			max-width: calc(100% - 12.5rem);
		}
	}
	table {
		width: 100%;
		table-layout: fixed;
	}
	th,
	td {
		padding: 0.5rem 0.75rem 0.5rem 0;
		text-align: start;
		vertical-align: baseline;
		overflow-wrap: break-word;
	}
	tr > :first-child {
		width: 22%;
	}
	tbody tr > * {
		border-top: 1px solid var(--line);
	}
	th[scope='row'] {
		color: var(--muted);
		font-weight: normal;
	}
	.warning {
		color: var(--danger);
	}
</style>
