<script lang="ts">
	import type { Snippet } from 'svelte';
	import { counted, someOf } from '../../ui/text.js';
	import { formatMoney } from '../money.js';
	import type { Lead, Overview } from '../overview.js';
	import Icon from './Icon.svelte';

	const SHORT = 3, LEADS = 4, GROUPS = 4, BOOKINGS = 4;
	type Props = {
		of: Overview;
		/** The ID of the trip, for the map. */
		trip: string;
		/** What else stands in the closed line. */
		hints: string[];
		offline: boolean;
		open: boolean;
		/** The address of a tab, with one kind of the shortlist. Null when the owner has hidden it. */
		tab: (id: string, kind?: string) => string | null;
		onlead: (lead: Lead) => void;
		children?: Snippet;
	};
	let { of, trip, hints, offline, open = $bindable(), tab, onlead, children }: Props = $props();

	const all = $derived([...of.open.map((line) => line.short), of.packing?.left ? `${of.packing.left} to pack` : '', ...hints].filter(Boolean));
	/** The closed card stays a glance. */
	const short = $derived((all.length > SHORT + 1 ? [...all.slice(0, SHORT), `${all.length - SHORT} more`] : all).join(' · '));
	const sums = $derived(of.costs?.totals.map((t) => formatMoney(t.minor, t.currency)).join(' · ') ?? '');
</script>

{#snippet head(title: string, href: string | null)}
	<h2>{#if href}<a {href} data-sveltekit-reset="false">{title}<Icon name="right" /></a>{:else}{title}{/if}</h2>
{/snippet}
{#snippet spots(label: string, list: { id: string; name: string }[])}
	<p><span class="muted">{label}:</span> {#each list.slice(0, LEADS) as { id, name }, i (id)}{i ? ', ' : ''}{#if offline}{name}{:else}<a href="/places/{encodeURIComponent(id)}">{name}</a>{/if}{/each}{#if list.length > LEADS}{' '}and {list.length - LEADS} more{/if}</p>
{/snippet}

<details class="panel" bind:open>
	<summary>
		<span class="title">Overview</span>
		{#if short}<span class="short">{short}</span>{/if}
		{#if sums}<span class="number sums"><span class="visually-hidden">Trip total </span>{sums}</span>{/if}
	</summary>
	<div class="parts">
		{#if of.open.length}
			<section class="still">
				<h2>Still open</h2>
				<dl>
					{#each of.open as line (line.id)}
						<div>
							<dt>{#if line.id === 'nights' || line.id === 'clashes'}<Icon name="alert" />{/if}{line.label}</dt>
							<dd>
								{#each line.leads.slice(0, LEADS) as lead, i (i)}
									{#if lead.ideas !== undefined}<a class="lead" href={tab('ideas', lead.ideas)} data-sveltekit-reset="false"><span>{lead.text}</span></a>
									{:else}<button type="button" class="lead" onclick={() => onlead(lead)}><span>{lead.text}</span></button>{/if}
								{/each}
								{#if line.leads.length > LEADS}<span class="lead muted">and {line.leads.length - LEADS} more</span>{/if}
							</dd>
						</div>
					{/each}
				</dl>
			</section>
		{/if}
		{#if of.bookings.length}
			<section>
				{@render head('Bookings and tickets', null)}
				<ul role="list">
					{#each of.bookings.slice(0, BOOKINGS) as { id, name, when, code, papers } (id)}
						<li>
							<button type="button" class="lead" onclick={() => onlead({ text: name, item: id })}><span>{name}</span></button>
							<span class="muted small">{[when, code].filter(Boolean).join(' · ')}{#each papers as { title, url, file }, i (i)}{' · '}{#if url}<a href={url} rel="noreferrer">{title}</a>{:else}{title}{file ? `, ${file} in the vault` : ''}{/if}{/each}</span>
						</li>
					{/each}
				</ul>
				{#if of.bookings.length > BOOKINGS}
					{const href = $derived(tab('costs'))}
					<p>{#if href}<a {href} data-sveltekit-reset="false">{of.bookings.length - BOOKINGS} more</a>{:else}<span class="muted">{of.bookings.length - BOOKINGS} more</span>{/if}</p>
				{/if}
			</section>
		{/if}
		{#if of.packing}
			{const { total, left, groups } = $derived(of.packing)}
			<section>
				{@render head('Packing', tab('packing'))}
				<p>{left ? `${total - left} of ${total} packed` : `All ${total} packed`}</p>
				{#each groups.slice(0, GROUPS) as { place, names } (place)}
					<p>{#if groups.length > 1 || place}<span class="muted">{place || 'Other'}:</span>{' '}{/if}{someOf(names)}</p>
				{/each}
				{#if groups.length > GROUPS}<p class="muted">and {counted(groups.length - GROUPS, 'other place')}</p>{/if}
			</section>
		{/if}
		{#if of.places}
			{const { planned, mapped, saved, unplaced } = $derived(of.places)}
			<section>
				{@render head('Places', null)}
				{#if planned}<p>{planned} in the plan</p>{/if}
				{#if saved.length}{@render spots('Not on a day yet', saved)}{/if}
				{#if unplaced.length}{@render spots('Not on the map', unplaced)}{/if}
				{#if mapped && !offline}<p><a class="lead" href="/explore/map?at=trip:{encodeURIComponent(trip)}" data-sveltekit-reload>Show on the map</a></p>{/if}
			</section>
		{/if}
		{#if of.costs}
			<section>
				{@render head('Costs', tab('costs'))}
				{#each of.costs.totals as total (total.currency)}
					<p class="number">{formatMoney(total.minor, total.currency)}{#if total.byState.confirmed}, <span class="muted">{total.byState.confirmed === total.minor ? 'confirmed' : `${formatMoney(total.byState.confirmed, total.currency)} of it confirmed`}</span>{/if}</p>
				{/each}
				{#if of.costs.missing}<p class="muted">{of.costs.missing} without a price</p>{/if}
				{#if of.costs.alternatives}<p class="muted">{counted(of.costs.alternatives, 'alternative')} not in the total</p>{/if}
			</section>
		{/if}
	</div>
	{#if children}<div class="more">{@render children()}</div>{/if}
</details>

<style>
	details {
		container-type: inline-size;
		padding-block: 0;
		overflow-wrap: anywhere;
	}
	/* The open things stand below the name on a phone, and beside it where there is room. */
	summary {
		display: grid;
		grid-template-columns: auto auto minmax(0, 1fr) auto;
		align-items: baseline;
		min-height: 2.75rem;
		margin-inline: calc(-1 * var(--inset));
		padding: 0.6875rem var(--inset);
		border-radius: var(--radius);
		cursor: pointer;
	}
	summary:focus-visible {
		outline-offset: -3px;
	}
	.title {
		font-weight: 640;
	}
	.short {
		grid-column: 2 / -1;
		grid-row: 2;
		color: var(--muted);
		font-size: 0.9375rem;
	}
	/* The open card says it in its rows. */
	[open] .short {
		display: none;
	}
	.sums {
		grid-area: 1 / 4;
		font-weight: 600;
	}
	.parts {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(min(13rem, 100%), 1fr));
		gap: 1.5rem;
		padding-block: 0.875rem 1.25rem;
		border-top: 1px solid var(--line);
	}
	section {
		display: grid;
		align-content: start;
		gap: 0.25rem;
		min-width: 0;
		font-size: 0.9375rem;
	}
	.still {
		grid-column: 1 / -1;
	}
	h2 {
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 550;
		letter-spacing: 0;
	}
	h2 a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		margin-block: calc((1.25em - var(--target)) / 2);
		text-decoration: none;
	}
	h2 :global(svg) {
		width: 1rem;
		height: 1rem;
	}
	dl > div {
		display: grid;
		grid-template-columns: 8.25rem minmax(0, 1fr);
		gap: 0 0.75rem;
	}
	dl > div + div {
		border-top: 1px solid var(--line);
	}
	dt {
		display: flex;
		align-items: center;
		gap: 0.375rem;
		align-self: start;
		min-height: var(--target);
		color: var(--muted);
	}
	dt :global(svg) {
		width: 1.125rem;
		height: 1.125rem;
		color: var(--warn);
	}
	dd {
		display: flex;
		flex-wrap: wrap;
		gap: 0 1rem;
		min-width: 0;
	}
	.lead {
		display: inline-flex;
		align-items: center;
		min-width: 0;
		min-height: var(--target);
		padding: 0;
		border: 0;
		background: none;
		font-weight: 550;
		text-align: start;
		text-decoration: none;
	}
	.lead:not(.muted) {
		color: var(--accent);
		cursor: pointer;
	}
	.lead:hover:not(.muted) {
		text-decoration: underline;
	}
	/* A question can be long. */
	.lead > span {
		padding-block: 0.25rem;
		display: -webkit-box;
		overflow: hidden;
		-webkit-box-orient: vertical;
		-webkit-line-clamp: 3;
		line-clamp: 3;
	}
	li {
		display: grid;
		justify-items: start;
		padding-bottom: 0.375rem;
	}
	.more {
		border-top: 1px solid var(--line);
	}
	/* With large text, the label stands above what it leads to. */
	@container (width < 17rem) {
		dl > div {
			grid-template-columns: minmax(0, 1fr);
		}
	}
	@container (width >= 44rem) {
		.short {
			grid-area: 1 / 3;
			padding-inline: 1rem;
		}
	}
</style>
