<script lang="ts">
	import type { Theme } from './theme.js';
	import { useTheme } from './theme.svelte.js';
	const NEXT: Record<Theme, Theme> = { system: 'light', light: 'dark', dark: 'system' };
	const LABEL: Record<Theme, string> = {
		system: 'Theme: follows your device',
		light: 'Theme: light',
		dark: 'Theme: dark'
	};

	const preference = useTheme();
	const theme = $derived(preference.preference);
</script>

<button class="toggle" onclick={() => preference.set(NEXT[theme])} aria-label={LABEL[theme]} title={LABEL[theme]}>
	{#if theme === 'light'}
		<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="4.5" /><path d="M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8" /></svg>
	{:else if theme === 'dark'}
		<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5Z" /></svg>
	{:else}
		<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="8.5" /><path d="M12 3.5v17a8.5 8.5 0 0 0 0-17Z" class="fill" /></svg>
	{/if}
</button>

<style>
	.toggle {
		position: fixed;
		top: max(0.9rem, env(safe-area-inset-top));
		right: max(0.9rem, env(safe-area-inset-right));
		z-index: 10;
		display: grid;
		place-items: center;
		width: 2.75rem;
		height: 2.75rem;
		border: 1px solid var(--line);
		border-radius: 50%;
		background: color-mix(in oklab, var(--bg) 80%, transparent);
		backdrop-filter: blur(8px);
		color: var(--muted);
		cursor: pointer;
		transition: color 0.15s, border-color 0.15s;
	}
	.toggle:hover,
	.toggle:focus-visible {
		color: var(--text);
		border-color: var(--muted);
	}
	svg {
		width: 1.15rem;
		height: 1.15rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.8;
		stroke-linecap: round;
	}
	.fill {
		fill: currentColor;
		stroke: none;
	}
</style>
