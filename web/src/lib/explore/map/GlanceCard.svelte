<script lang="ts">
	import type { ExploreNode } from '../types.js';
	import type { Drawn } from './layers.js';
	import { isApproximate } from './layers.js';

	/** One record, or the first few of a cluster: what it is before it opens. */
	export type Glance = {
		nodes: ExploreNode[];
		total: number;
		faces: Map<string, Drawn>;
		links: (id: string) => number;
		/** Optional cover photo ID (from the record itself or its linked trip). */
		picture?: string;
		/** Optional short highlight meta (e.g. "6 stops · 1 film"). */
		summary?: string;
	};
	let { glance, dark, onopen, onclose }: {
		glance: Glance;
		dark: boolean;
		/** Without it the card only shows, as below a pointer. */
		onopen?: (id: string) => void;
		onclose?: () => void;
	} = $props();
	const SHOWN = 4;
	const one = $derived(glance.nodes.length === 1 && glance.total === 1 ? glance.nodes[0] : undefined);
	const listed = $derived(onopen ? glance.nodes : glance.nodes.slice(0, SHOWN));
	const rest = $derived(glance.total - listed.length);
	const count = $derived(one ? glance.links(one.id) : 0);
	const days = ({ start, end }: ExploreNode) => (start ? (end && end !== start ? `${start} – ${end}` : start) : '');
	/** The days stand in many details already. */
	const line = (node: ExploreNode) => [node.start && !node.detail.includes(node.start) ? days(node) : '', node.detail].filter(Boolean).join(' · ');
</script>

{#snippet badge(node: ExploreNode)}
	{const face = $derived(glance.faces.get(node.id))}
	<span class={['badge', face?.look]} style:--hue={face?.layer.colour[Number(dark)] ?? 'var(--accent)'}>
		<svg viewBox="0 0 24 24" aria-hidden="true"><path d={face?.layer.icon ?? 'M12 5v14M5 12h14'} /></svg>
	</span>
{/snippet}

{#if one}
	{const cover = $derived(glance.picture || one.picture)}
	<div class={['single', { pictured: Boolean(cover && !onopen) }]}>
		{#if cover}
			<div class="cover">
				<img src="/api/life/pictures/{cover}?size=small" alt="" loading="lazy" decoding="async" draggable="false" />
			</div>
		{/if}
		<div class="body">
			{@render badge(one)}
			<div class="about">
				<strong>{one.label}</strong>
				<small>{glance.summary || line(one) || one.kind}</small>
				<small class="facts">
					{#if isApproximate(one)}<span class="tag">Approximate</span>{/if}
					{#if one.sample}<span class="tag">Example</span>{/if}
					{#if count && !glance.summary}<span>{count === 1 ? '1 link' : `${count} links`}</span>{/if}
				</small>
			</div>
			{#if onopen}<button class="button primary open-btn" onclick={() => onopen(one.id)}>Details</button>{/if}
		</div>
	</div>
{:else}
	<div class="many">
		<p class="head"><strong>{glance.total} here</strong></p>
		{#each listed as node (node.id)}
			{#if onopen}
				<button class="line" onclick={() => onopen(node.id)}>{@render badge(node)}<span class="about"><strong>{node.label}</strong><small>{line(node)}</small></span></button>
			{:else}
				<div class="line">{@render badge(node)}<span class="about"><strong>{node.label}</strong></span></div>
			{/if}
		{/each}
		{#if rest > 0}<small>and {rest} more</small>{/if}
	</div>
{/if}
{#if onclose}<button class="button icon" aria-label="Close" onclick={onclose}><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg></button>{/if}

<style>
	.single {
		flex: 1;
		display: grid;
		gap: 0.55rem;
		min-width: 0;
	}
	.cover {
		position: relative;
		width: 100%;
		aspect-ratio: 16 / 9;
		border-radius: 0.9rem;
		overflow: hidden;
		background: var(--fill);
	}
	.cover img {
		display: block;
		width: 100%;
		height: 100%;
		object-fit: cover;
	}
	.body {
		display: flex;
		align-items: center;
		gap: 0.7rem;
		min-width: 0;
	}
	.badge {
		flex: none;
		display: grid;
		place-items: center;
		width: 2.125rem;
		height: 2.125rem;
		border-radius: 50%;
		background: var(--hue);
		color: light-dark(#ffffff, #0b1b20);
	}
	.badge:is(.dashed, .faint) {
		border: 1.75px dashed var(--hue);
		background: none;
		color: var(--hue);
	}
	.badge.faint {
		border-style: solid;
		opacity: 0.75;
	}
	.badge svg {
		width: 1.125rem;
		height: 1.125rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 2;
		stroke-linecap: round;
		stroke-linejoin: round;
	}
	.about {
		flex: 1;
		display: grid;
		gap: 0.0625rem;
		min-width: 0;
		text-align: left;
	}
	strong {
		overflow: hidden;
		text-overflow: ellipsis;
		font-weight: 620;
		letter-spacing: -0.01em;
		line-height: 1.3;
	}
	small {
		color: var(--muted);
		font-size: 0.8125rem;
		line-height: 1.35;
	}
	.facts {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.25rem 0.5rem;
		margin-top: 0.125rem;
	}
	.many {
		flex: 1;
		display: grid;
		gap: 0.375rem;
		min-width: 0;
	}
	.many strong {
		white-space: nowrap;
	}
	.line {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-width: 0;
		width: 100%;
		padding: 0;
		border: 0;
		background: none;
	}
	button.line {
		min-height: 2.75rem;
		padding: 0.375rem 0.5rem;
		margin: 0 -0.5rem;
		width: calc(100% + 1rem);
		border-radius: 0.875rem;
		cursor: pointer;
	}
	button.line + button.line {
		border-top: 1px solid var(--line);
		border-radius: 0.5rem;
	}
	.open-btn {
		flex: none;
		min-height: 2.25rem;
		padding: 0 0.875rem;
		font-size: 0.875rem;
	}
	button.line:hover {
		background: var(--fill);
	}
	div.line .badge {
		width: 1.5rem;
		height: 1.5rem;
	}
	div.line .badge svg {
		width: 0.875rem;
		height: 0.875rem;
	}
</style>
