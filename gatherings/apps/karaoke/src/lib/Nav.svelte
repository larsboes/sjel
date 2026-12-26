<script lang="ts">
	import { totalSlides, decks } from '#lib/decks.js';

	let { subtitle = '' }: { subtitle?: string } = $props();
</script>

<header>
	<div class="title">
		<a href="/" class="brand">PowerPoint Karaoke</a>
		<p class="muted">
			{decks.length} Decks · {totalSlides} Folien{#if subtitle}<span class="sep">·</span>{subtitle}{/if}
		</p>
	</div>
	<form method="POST" action="/logout">
		<button class="btn quiet small">Abmelden</button>
	</form>
</header>

<style>
	header {
		display: flex;
		align-items: start;
		justify-content: space-between;
		gap: 1rem;
		padding: 2.5rem 3.5rem 1.5rem 0;
	}
	.brand {
		font-size: clamp(1.6rem, 4.5vw, 2.6rem);
		font-weight: 750;
		letter-spacing: -0.035em;
		color: var(--text);
		text-decoration: none;
	}
	.title p {
		margin: 0.35rem 0 0;
		font-size: 0.95rem;
	}
	.sep {
		margin: 0 0.5rem;
		opacity: 0.5;
	}
	form {
		flex-shrink: 0;
	}
</style>
