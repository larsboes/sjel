<script lang="ts">
	import { page } from '$app/state';

	let { label, tabs }: { label: string; tabs: { href: string; label: string }[] } = $props();
</script>

<nav aria-label={label}>
	<div class="segments">
		{#each tabs as { href, label } (href)}
			<a {href} aria-current={page.url.pathname === href ? 'page' : undefined}>{label}</a>
		{/each}
	</div>
</nav>

<style>
	nav {
		min-width: 0;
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
