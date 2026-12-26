<script lang="ts">
	import Nav from '#lib/Nav.svelte';
	import { thumbUrl, type Deck } from '#lib/decks.js';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	let query = $state('');

	const matches = (deck: Deck) => {
		const q = query.trim().toLowerCase();
		if (!q) return true;
		return [deck.title, deck.subtitle, deck.categoryLabel].some((s) => s.toLowerCase().includes(q));
	};

	const groups = $derived(
		data.groups
			.map((group) => ({ ...group, decks: group.decks.filter(matches) }))
			.filter((group) => group.decks.length > 0)
	);
	const hits = $derived(groups.reduce((n, group) => n + group.decks.length, 0));
</script>

<svelte:head>
	<title>PowerPoint Karaoke</title>
	<meta name="description" content="Die Deck-Bibliothek für PowerPoint Karaoke." />
</svelte:head>

<main>
	<Nav />

	<div class="tools">
		<label class="search">
			<svg viewBox="0 0 24 24" aria-hidden="true"
				><circle cx="10.5" cy="10.5" r="6.5" /><path d="M15.5 15.5 21 21" /></svg
			>
			<input bind:value={query} type="search" placeholder="Deck suchen" aria-label="Deck suchen" />
		</label>
		{#if data.random}
			<a class="btn" href="/play/{data.random}">Überrasch mich</a>
		{/if}
	</div>

	{#each groups as group (group.id)}
		<section>
			<h2>
				{group.label}
				<span class="count muted">{group.decks.length}</span>
			</h2>
			<ul class="grid">
				{#each group.decks as deck (deck.slug)}
					<li>
						<article>
							<a class="art" href="/d/{deck.slug}" tabindex="-1" aria-hidden="true">
								<img
									src={thumbUrl(deck)}
									alt=""
									width={360}
									height={203}
									loading="lazy"
									decoding="async"
								/>
							</a>
							<div class="body">
								<h3><a href="/d/{deck.slug}">{deck.title}</a></h3>
								<p class="sub muted">{deck.subtitle}</p>
								<div class="foot">
									<span class="meta muted">{deck.slides} Folien</span>
									{#if deck.visibility === 'unlisted'}<span class="tag">nicht im Katalog</span>{/if}
									<a class="btn small play" href="/play/{deck.slug}">Spielen</a>
								</div>
							</div>
						</article>
					</li>
				{/each}
			</ul>
		</section>
	{/each}

	{#if hits === 0}
		<p class="empty">
			Nichts gefunden für „{query}“. <button class="link" onclick={() => (query = '')}>Suche leeren</button>
		</p>
	{/if}

	<footer>
		<p class="muted">
			Jede Folie einmal ansehen, dann fünf Minuten reden. Kein Skript, keine Gnade.
		</p>
	</footer>
</main>

<style>
	main {
		max-width: 82rem;
		margin: 0 auto;
		padding: 0 clamp(1rem, 3vw, 2.5rem) 5rem;
	}
	.tools {
		display: flex;
		flex-wrap: wrap;
		gap: 0.6rem;
		margin-bottom: 2.5rem;
	}
	.search {
		position: relative;
		flex: 1 1 16rem;
		display: flex;
		align-items: center;
	}
	.search svg {
		position: absolute;
		left: 0.85rem;
		width: 1.1rem;
		height: 1.1rem;
		fill: none;
		stroke: var(--muted);
		stroke-width: 1.9;
		stroke-linecap: round;
		pointer-events: none;
	}
	.search input {
		padding-left: 2.6rem;
		border-radius: 999px;
		background: var(--surface);
	}
	section {
		margin-bottom: 2.75rem;
	}
	h2 {
		display: flex;
		align-items: baseline;
		gap: 0.6rem;
		margin: 0 0 0.9rem;
		font-size: 1.05rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		color: var(--muted);
		font-weight: 650;
	}
	.count {
		font-size: 0.8rem;
		opacity: 0.7;
	}
	.grid {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(100%, 19rem), 1fr));
		gap: 1.1rem;
		margin: 0;
		padding: 0;
		list-style: none;
	}
	article {
		display: flex;
		flex-direction: column;
		height: 100%;
		background: var(--raised);
		border: 1px solid var(--line);
		border-radius: calc(var(--radius) + 4px);
		overflow: hidden;
		transition:
			border-color 0.15s,
			transform 0.15s;
	}
	article:hover {
		border-color: color-mix(in oklab, var(--accent) 55%, var(--line));
		transform: translateY(-2px);
	}
	.art {
		display: block;
		aspect-ratio: 16 / 9;
		background: var(--surface);
		border-bottom: 1px solid var(--line);
	}
	.art img {
		display: block;
		width: 100%;
		height: 100%;
		object-fit: cover;
	}
	.body {
		display: flex;
		flex-direction: column;
		gap: 0.3rem;
		padding: 0.9rem 1rem 1rem;
		flex: 1;
	}
	h3 {
		margin: 0;
		font-size: 1.02rem;
		line-height: 1.25;
		letter-spacing: -0.015em;
	}
	h3 a {
		color: var(--text);
		text-decoration: none;
	}
	h3 a:hover {
		text-decoration: underline;
	}
	.sub {
		margin: 0;
		font-size: 0.875rem;
		line-height: 1.4;
	}
	.foot {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		margin-top: auto;
		padding-top: 0.7rem;
	}
	.meta {
		font-size: 0.8rem;
		font-variant-numeric: tabular-nums;
	}
	.tag {
		font-size: 0.72rem;
		padding: 0.1rem 0.45rem;
		border-radius: 999px;
		border: 1px solid var(--line);
		color: var(--muted);
		white-space: nowrap;
	}
	.play {
		margin-left: auto;
	}
	.empty {
		padding: 3rem 0;
		text-align: center;
		color: var(--muted);
	}
	.link {
		border: 0;
		background: none;
		color: var(--accent-text);
		font: inherit;
		cursor: pointer;
		text-decoration: underline;
	}
	footer {
		margin-top: 3rem;
		padding-top: 1.5rem;
		border-top: 1px solid var(--line);
		font-size: 0.9rem;
	}
</style>
