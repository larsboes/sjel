<script lang="ts">
	import { page } from '$app/state';

	let { label, tabs }: { label: string; tabs: { href: string; label: string }[] } = $props();

	/** On a phone the row can be wider than the screen. The open view stays in sight. */
	function show(nav: HTMLElement) {
		const open = nav.querySelector<HTMLElement>('[aria-current]');
		if (open) nav.scrollLeft = open.offsetLeft - (nav.clientWidth - open.offsetWidth) / 2;
	}
</script>

<nav aria-label={label} {@attach show}>
	<div class="segments">
		{#each tabs as { href, label } (href)}
			<a {href} aria-current={page.url.pathname === href ? 'page' : undefined}>{label}</a>
		{/each}
	</div>
</nav>

<style>
	nav {
		position: relative;
		min-width: 0;
		border-radius: calc(var(--target) / 2);
		flex-wrap: nowrap;
		overflow-x: auto;
		scrollbar-width: none;
	}
	.segments a {
		white-space: nowrap;
	}
	@media (width < 30rem) {
		.segments {
			display: flex;
		}
		.segments a {
			flex: 1 0 auto;
			justify-content: center;
			padding-inline: 0.625rem;
			font-size: 0.875rem;
		}
	}
</style>
