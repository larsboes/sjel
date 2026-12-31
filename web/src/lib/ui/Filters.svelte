<script lang="ts">
	import { onMount, type Snippet } from 'svelte';
	import { goto } from '$app/navigation';
	import type { Option } from '#lib/ui/filter.js';

	type Props = {
		label: string;
		search: string;
		/** The name of the filter in the address. */
		name: string;
		legend: string;
		options: Option[];
		selected: string;
		/** What the list below holds now, such as `12 of 513 repositories`. */
		result: string;
		/** The server filters this list, so typing waits for a pause. */
		remote?: boolean;
		/** The search and the menus share one line, also on a phone. */
		tight?: boolean;
		/** Off while the list shows everything. Then only a screen reader gets the result. */
		narrowed?: boolean;
		more?: Snippet;
		/** Buttons for the whole list, beside the result. */
		actions?: Snippet;
	};
	let { label, search, name, legend, options, selected, result, remote = false, tight = false, narrowed = true, more, actions }: Props = $props();
	let form: HTMLFormElement;
	/** Bound, because a plain value would wipe the letters that somebody types before the page has started. */
	let text = $derived(search);

	const PAUSE = 180;
	let timer: ReturnType<typeof setTimeout> | undefined;
	function typed(event: Event) {
		clearTimeout(timer);
		if (remote && (event.target as Element).matches('[type="search"]')) timer = setTimeout(update, PAUSE);
		else update();
	}
	onMount(() => {
		if (text !== search) update();
		return () => clearTimeout(timer);
	});

	// The address holds the filters, so a reload, a link and Back show the same list. It also works without JS.
	function update() {
		clearTimeout(timer);
		const query = new URLSearchParams();
		for (const [key, value] of new FormData(form)) if (value) query.append(key, String(value));
		goto(`?${query}`, { replace: true, reset: false });
	}
</script>

<form
	bind:this={form}
	role="search"
	oninput={typed}
	onsubmit={(event) => {
		event.preventDefault();
		update();
	}}
>
	<div class={['top', { tight }]}>
		<label class="visually-hidden" for="search">{label}</label>
		<div class="field">
		<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M10.500 17a6.500 6.500 0 1 0 0-13 6.500 6.500 0 0 0 0 13ZM15.500 15.500 20 20" /></svg>
		<input
			id="search"
			type="search"
			name="q"
			bind:value={text}
			placeholder={label}
			autocomplete="off"
			autocapitalize="none"
			spellcheck="false"
			enterkeyhint="search"
		/>
		</div>
		{@render more?.()}
	</div>
	{#if options.length}
	<fieldset>
		<legend class="visually-hidden">{legend}</legend>
		{#each options as { value, label, count } (value)}
			<label class="chip">
				<input type="radio" {name} {value} checked={value === selected} />
				{label} <span class="number">{count}</span>
			</label>
		{/each}
	</fieldset>
	{/if}
	<button class="visually-hidden">Search</button>
	<div class={narrowed ? 'result' : 'visually-hidden'}>
		<p class="muted small" role="status">{result}</p>
		{@render actions?.()}
	</div>
</form>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
		min-width: 0;
	}
	.top {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	input[type='search'],
	.top :global(select) {
		min-height: var(--target);
		padding-block: 0;
		padding-left: 0.875rem;
		border: 0;
		border-radius: calc(var(--target) / 2);
		background-color: var(--card);
		box-shadow: var(--raise);
	}
	input[type='search'] {
		width: 100%;
		min-width: 0;
		/* iOS zooms into a smaller field. */
		font-size: 1rem;
		appearance: none;
	}
	input[type='search'] {
		padding-left: 2.375rem;
	}
	.field {
		position: relative;
		display: grid;
		flex: 1 1 16rem;
		min-width: 0;
	}
	.tight .field {
		flex-basis: 9rem;
	}
	.field .icon {
		position: absolute;
		top: 50%;
		left: 0.75rem;
		width: 1.125rem;
		height: 1.125rem;
		color: var(--muted);
		translate: 0 -50%;
		pointer-events: none;
	}
	.top :global(select) {
		flex: 1 1 8rem;
		min-width: 0;
		max-width: 100%;
	}
	input::placeholder {
		color: var(--muted);
		opacity: 1;
	}
	fieldset {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
		min-width: 0;
		margin: 0;
		padding: 0;
		border: 0;
	}
	.result {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}
	.result p {
		margin-right: auto;
	}
</style>
