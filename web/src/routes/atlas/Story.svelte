<script lang="ts">
	// A link with a line below it: a story, or a thing with its state.
	import { STATES, type State } from '#lib/atlas/live.js';
	import Shape from './Shape.svelte';

	let { href, title, text, state }: { href: string; title: string; text: string; state?: State } = $props();
</script>

<a class={state && 'state-' + state} {href}>
	<strong>{#if state}<Shape form={state} />{' '}{/if}{title}{#if state}<span class="visually-hidden">, {STATES[state]}</span>{/if}</strong>
	<span class="muted">{text}</span>
</a>

<style>
	a {
		display: grid;
		gap: 0.1rem;
		padding-block: 0.4rem;
		text-decoration: none;
	}

	strong {
		font-weight: 500;
		font-size: 0.9375rem;
	}

	.muted {
		font-size: 0.8125rem;
	}

	a:hover strong {
		color: var(--accent);
	}

	a :global(svg) {
		color: var(--state);
	}
</style>
