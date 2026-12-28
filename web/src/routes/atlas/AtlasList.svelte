<script lang="ts">
	// Everything in words, by layer, with a field to find it. It is also the page without the map.
	import { find, type AtlasIndex } from '#lib/atlas/model.js';
	import { KINDS, LAYERS, type Entity } from '#lib/atlas/types.js';
	import { count, href } from '#lib/atlas/view.js';
	import Fold from './Fold.svelte';

	let { index }: { index: AtlasIndex } = $props();

	let details = $state<HTMLDetailsElement>();
	let input = $state<HTMLInputElement>();
	let query = $state('');

	const found = $derived(query.trim() ? find(index.atlas, query) : null);
	const layers = $derived(
		LAYERS.map((l) => ({
			...l,
			things: index.atlas.entities
				.filter((e) => e.layer === l.id)
				.sort((a, b) => Number(a.kind === 'technology') - Number(b.kind === 'technology'))
		}))
	);

	/** Opens the list with the cursor in its field. */
	export function open() {
		if (!details || !input) return;
		details.open = true;
		input.focus();
		details.scrollIntoView({ block: 'start' });
	}
</script>

{#snippet row(e: Entity)}
	<li>
		<a href={href({ at: e.id })}>{e.name}</a>
		<span class="muted">{KINDS[e.kind].label}. {e.summary}</span>
	</li>
{/snippet}

<section class="list" aria-label="List">
	<Fold title="Everything as a list" n={index.atlas.entities.length} hint="/" bind:element={details}>
		<label>
			<span>Find in the atlas</span>
			<input type="search" bind:value={query} bind:this={input} autocomplete="off" spellcheck="false" />
		</label>
		<p class="visually-hidden" role="status">{found ? count(found.length, 'result') : ''}</p>
		{#if found}
			<ul>
				{#each found as e (e.id)}{@render row(e)}{:else}<li class="muted">Nothing found for “{query}”.</li>{/each}
			</ul>
		{:else}
			{#each layers as layer (layer.id)}
				<h2>{layer.label} <span class="muted">{layer.question}</span></h2>
				<ul>
					{#each layer.things as e (e.id)}{@render row(e)}{/each}
				</ul>
			{/each}
		{/if}
	</Fold>
</section>

<style>
	.list {
		margin-top: 1.5rem;
	}

	.list :global(details) {
		scroll-margin-top: 5rem;
	}

	label {
		display: grid;
		gap: 0.3rem;
		max-width: 24rem;
		padding-block: 0.25rem 0.75rem;
		font-size: 0.8125rem;
	}

	input {
		min-height: 2.5rem;
		padding-inline: 0.8rem;
		border: 1px solid var(--outline);
		border-radius: 0.6rem;
		background: var(--surface);
		font-size: 1rem;
	}

	h2 {
		margin: 1rem 0 0.25rem;
		font-size: 1rem;
		letter-spacing: -0.01em;
	}

	h2 span {
		font-weight: 400;
		font-size: 0.875rem;
		letter-spacing: 0;
	}

	ul {
		list-style: none;
		margin: 0;
		padding: 0 0 1rem;
		columns: 22rem;
		column-gap: 2rem;
	}

	li {
		padding-block: 0.3rem;
		font-size: 0.875rem;
		line-height: 1.4;
		break-inside: avoid;
	}

	li a {
		font-weight: 500;
	}

	/* The field needs a script. The list does not. */
	@media (scripting: none) {
		label {
			display: none;
		}
	}
</style>
