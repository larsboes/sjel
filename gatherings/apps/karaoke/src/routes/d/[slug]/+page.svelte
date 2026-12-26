<script lang="ts">
	import Nav from '#lib/Nav.svelte';
	import { formatBytes, pdfUrl } from '#lib/decks.js';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const deck = $derived(data.deck);
</script>

<svelte:head>
	<title>{deck.title} · PowerPoint Karaoke</title>
</svelte:head>

<main>
	<Nav subtitle={deck.categoryLabel} />

	<a class="back" href="/">← Alle Decks</a>

	<div class="head">
		<div class="cover">
			<img src={data.thumb} alt="Titelfolie von {deck.title}" width={640} height={360} />
		</div>
		<div class="info">
			<h1>{deck.title}</h1>
			<p class="sub">{deck.subtitle}</p>
			<dl>
				<div><dt>Kategorie</dt><dd>{deck.categoryLabel}</dd></div>
				<div><dt>Folien</dt><dd>{deck.slides}</dd></div>
				<div><dt>Jahr</dt><dd>{deck.year}</dd></div>
				{#if deck.pdfBytes}
					<div><dt>PDF</dt><dd>{formatBytes(deck.pdfBytes)}</dd></div>
				{/if}
			</dl>
			<div class="acts">
				<a class="btn" href="/play/{deck.slug}">Spielen</a>
				{#if deck.pdfBytes}
					<a class="btn quiet" href={pdfUrl(deck)} download="{deck.slug}.pdf">PDF laden</a>
				{/if}
			</div>
			{#if deck.visibility === 'unlisted'}
				<p class="note">
					Dieses Deck steht nicht im Katalog. Es ist nur über diesen Link erreichbar.
				</p>
			{/if}
		</div>
	</div>

	<h2>Alle {deck.slides} Folien</h2>
	<ol class="strip">
		{#each data.slides as src, i (src)}
			<li>
				<a href="/play/{deck.slug}#{i + 1}">
					<img src={src} alt="Folie {i + 1}" width={1920} height={deck.height} loading="lazy" decoding="async" />
					<span class="num">{i + 1}</span>
				</a>
			</li>
		{/each}
	</ol>
</main>

<style>
	main {
		max-width: 72rem;
		margin: 0 auto;
		padding: 0 clamp(1rem, 3vw, 2.5rem) 5rem;
	}
	.back {
		display: inline-block;
		font-size: 0.9rem;
		text-decoration: none;
		color: var(--muted);
	}
	.back:hover {
		color: var(--text);
	}
	.head {
		display: grid;
		grid-template-columns: minmax(0, 1.15fr) minmax(0, 1fr);
		gap: clamp(1rem, 3vw, 2.5rem);
		align-items: start;
		margin: 1rem 0 3rem;
	}
	@media (max-width: 52rem) {
		.head {
			grid-template-columns: 1fr;
		}
	}
	.cover {
		border: 1px solid var(--line);
		border-radius: calc(var(--radius) + 4px);
		overflow: hidden;
		background: var(--surface);
	}
	.cover img {
		display: block;
		width: 100%;
		height: auto;
	}
	h1 {
		margin: 0 0 0.4rem;
		font-size: clamp(1.5rem, 3.4vw, 2.2rem);
	}
	.sub {
		margin: 0 0 1.2rem;
		color: var(--muted);
		font-size: 1.02rem;
	}
	dl {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(7rem, 1fr));
		gap: 0.8rem 1.2rem;
		margin: 0 0 1.4rem;
		padding: 0;
	}
	dt {
		font-size: 0.72rem;
		text-transform: uppercase;
		letter-spacing: 0.1em;
		color: var(--muted);
	}
	dd {
		margin: 0.1rem 0 0;
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}
	.acts {
		display: flex;
		flex-wrap: wrap;
		gap: 0.6rem;
	}
	.note {
		margin: 0.9rem 0 0;
		font-size: 0.85rem;
		color: var(--muted);
	}
	h2 {
		margin: 0 0 0.9rem;
		font-size: 0.85rem;
		text-transform: uppercase;
		letter-spacing: 0.1em;
		color: var(--muted);
	}
	.strip {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(100%, 14rem), 1fr));
		gap: 0.8rem;
		margin: 0;
		padding: 0;
		list-style: none;
	}
	.strip a {
		display: block;
		position: relative;
		border: 1px solid var(--line);
		border-radius: var(--radius);
		overflow: hidden;
		background: var(--surface);
	}
	.strip img {
		display: block;
		width: 100%;
		height: auto;
	}
	.num {
		position: absolute;
		left: 0.4rem;
		bottom: 0.4rem;
		min-width: 1.5rem;
		padding: 0.05rem 0.35rem;
		border-radius: 999px;
		background: color-mix(in oklab, var(--bg) 78%, transparent);
		color: var(--text);
		font-size: 0.72rem;
		font-variant-numeric: tabular-nums;
		text-align: center;
	}
</style>
