<script lang="ts">
	import { onMount } from 'svelte';
	import { applyTheme, currentTheme, THEMES, type Theme } from './theme.js';

	const LABELS: Record<Theme, string> = { system: 'Automatic', light: 'Light', dark: 'Dark' };
	let theme = $state<Theme>('system');
	onMount(() => {
		theme = currentTheme();
	});

	function next() {
		theme = THEMES[(THEMES.indexOf(theme) + 1) % THEMES.length]!;
		applyTheme(theme);
	}
</script>

<button type="button" onclick={next}>
	<svg viewBox="0 0 24 24" aria-hidden="true">
		<circle cx="12" cy="12" r="8" />
		<path d="M12 4a8 8 0 0 1 0 16Z" />
	</svg>
	<span><span class="visually-hidden">Appearance: </span>{LABELS[theme]}</span>
</button>

<style>
	button {
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
		padding: 0 0.75rem;
		border: 0;
		border-radius: 0.5rem;
		background: none;
		color: var(--muted);
		font-size: 0.875rem;
		cursor: pointer;
	}
	button:hover {
		color: var(--text);
	}
	svg {
		width: 1.125rem;
		height: 1.125rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.75;
	}
	path {
		fill: currentColor;
		stroke: none;
	}
</style>
