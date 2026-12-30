<script lang="ts">
	import { SETTINGS, type Group } from '#lib/search/areas.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import ThemeButton from '#lib/ui/ThemeButton.svelte';

	type Props = { groups: Group[]; isIn: (href: string) => boolean; onclose: () => void };
	let { groups, isIn, onclose }: Props = $props();
	/** The bar already shows the others. */
	const rest = $derived(
		[...groups, { title: 'App', areas: [SETTINGS] }].map(({ title, areas }: Group) => ({ title, areas: areas.filter(({ phone }) => !phone) }))
	);
</script>

<Sheet title="More" {onclose}>
	<nav aria-label="More areas">
		{#each rest as { title, areas } (title)}
			<h3>{title}</h3>
			<ul>
				{#each areas as { href, label, icon } (href)}
					<li>
						<a {href} data-sveltekit-reload={href === '/explore'} aria-current={isIn(href) ? 'page' : undefined} onclick={onclose}>
							<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={icon} /></svg>
							{label}
						</a>
					</li>
				{/each}
			</ul>
		{/each}
	</nav>
	<div class="appearance"><span>Appearance</span><ThemeButton /></div>
</Sheet>

<style>
	h3 {
		margin: 1rem 0 0.5rem;
		color: var(--muted);
		font-size: 0.8125rem;
	}
	h3:first-child {
		margin-top: 0;
	}
	ul {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.5rem;
	}
	a {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		min-height: 3.25rem;
		padding: 0 1rem;
		border-radius: var(--radius);
		background: var(--fill);
		color: var(--text);
		font-weight: 550;
		text-decoration: none;
	}
	a svg {
		color: var(--muted);
	}
	a[aria-current],
	a[aria-current] svg {
		color: var(--accent);
	}
	.appearance {
		display: flex;
		align-items: center;
		justify-content: space-between;
		min-height: 2.75rem;
		margin-top: 1rem;
	}
	.appearance :global(button) {
		min-height: 2.75rem;
	}
</style>
