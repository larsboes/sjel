<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';

	/** What matters most on a page of a list: a large picture, or the calm field without one. A page has one at most. */
	let { href, picture, src = '', above, title, below = '' }: { href: string; picture: string; /** Instead of a picture of a record. */ src?: string; above: string; title: string; below?: string } = $props();
	const pictured = $derived(Boolean(picture || src));
</script>

<a class={{ pictured }} {href}>
	{#if picture}<Picture id={picture} large />{:else if src}<img {src} alt="" fetchpriority="high" draggable="false" />{/if}
	<span class={['text', { pane: pictured }]}>
		<span class="small-line">{above}</span>
		<span class={['title', { long: title.length > 48 }]}>{title}</span>
		{#if below}<span class="small-line">{below}</span>{/if}
	</span>
</a>

<style>
	a {
		display: grid;
		padding: clamp(1.125rem, 4vw, 1.75rem);
		border-radius: 1.5rem;
		background: var(--deep-paint);
		box-shadow: var(--deep-shadow);
		color: var(--on-deep);
		text-decoration: none;
		transition: scale var(--spring);
	}
	.text {
		display: grid;
		gap: 0.25rem;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.pictured {
		position: relative;
		align-content: end;
		min-height: min(24rem, 52svh);
		padding: 0.75rem;
		border-radius: 1.875rem;
		box-shadow: var(--raise);
		overflow: clip;
	}
	img {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		border-radius: inherit;
		object-fit: cover;
	}
	.pane {
		position: relative;
		padding: 0.875rem 1.125rem 1rem;
	}
	a:active {
		scale: 0.985;
	}
	a:hover .title {
		text-decoration: underline;
		text-decoration-thickness: 1px;
		text-underline-offset: 0.2em;
	}
	.small-line {
		color: var(--on-deep-muted);
		font-weight: 560;
	}
	.title {
		font-size: 1.625rem;
		font-weight: 660;
		letter-spacing: -0.025em;
		line-height: 1.2;
	}
	/* A sentence, such as a next step. The page behind the link has all of it. */
	.long {
		display: -webkit-box;
		overflow: hidden;
		-webkit-box-orient: vertical;
		-webkit-line-clamp: 4;
		line-clamp: 4;
		font-size: 1.25rem;
		line-height: 1.3;
	}
</style>
