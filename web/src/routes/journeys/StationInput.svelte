<script lang="ts">
	import type { Station } from '#lib/server/journeys/rail.js';
	import type { Place } from './device.js';

	type Props = { id: string; label: string; place: Place; error?: string };
	let { id, label, place = $bindable(), error = $bindable() }: Props = $props();

	const WAIT_MS = 250;
	const MIN = 3;
	let options = $state.raw<Station[]>([]);
	let active = $state(-1);
	let open = $state(false);
	let message = $state('');
	let timer: ReturnType<typeof setTimeout>;
	let request: AbortController | undefined;

	function stop() {
		clearTimeout(timer);
		request?.abort();
	}
	function close() {
		stop();
		open = false;
		active = -1;
		message = '';
	}
	function typed(name: string) {
		place = { name };
		error = undefined;
		stop();
		if (name.trim().length < MIN) return close();
		timer = setTimeout(() => find(name.trim()), WAIT_MS);
	}
	async function find(query: string) {
		const mine = (request = new AbortController());
		let found: Station[] | undefined;
		try {
			const response = await fetch('/api/journeys/stations', {
				method: 'POST',
				headers: { 'X-Sjel': '1', 'Content-Type': 'application/json' },
				body: JSON.stringify({ query }),
				signal: mine.signal
			});
			if (response.ok) found = ((await response.json()) as { stations: Station[] }).stations;
		} catch {
			// The search itself also accepts a name, so the list is only a help.
		}
		if (mine.signal.aborted) return;
		options = (found ?? []).slice(0, 6);
		active = -1;
		open = options.length > 0;
		message = !found
			? 'The station list does not load. You can search with this name.'
			: options.length
				? `${options.length} ${options.length === 1 ? 'station' : 'stations'}`
				: 'No station has this name.';
	}
	function pick(option: Station) {
		place = { ...option };
		close();
	}
	function pressed(event: KeyboardEvent) {
		if (event.isComposing) return;
		if (event.key === 'Escape' && open) {
			event.preventDefault();
			close();
		} else if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && open) {
			event.preventDefault();
			const step = event.key === 'ArrowDown' ? 1 : -1;
			active = active < 0 && step < 0 ? options.length - 1 : (active + step + options.length) % options.length;
		} else if (event.key === 'Enter' && open && active >= 0) {
			event.preventDefault();
			pick(options[active]!);
		}
	}
	$effect(() => stop);
</script>

<div class="field">
	<label for={id}>{label}</label>
	<input
		{id}
		class="input"
		type="text"
		role="combobox"
		required
		maxlength="100"
		autocomplete="off"
		autocapitalize="words"
		autocorrect="off"
		spellcheck="false"
		aria-autocomplete="list"
		aria-expanded={open}
		aria-controls="{id}-list"
		aria-activedescendant={active >= 0 ? `${id}-${active}` : undefined}
		aria-invalid={error ? 'true' : undefined}
		aria-describedby={error ? `${id}-error` : undefined}
		value={place.name}
		oninput={(event) => typed(event.currentTarget.value)}
		onfocus={(event) => event.currentTarget.select()}
		onkeydown={pressed}
		onblur={close}
	/>
	<ul id="{id}-list" role="listbox" aria-label="{label}: stations" hidden={!open}>
		{#each options as option, index (option.id)}
			<!-- The input keeps the focus and handles the keys. -->
			<!-- svelte-ignore a11y_click_events_have_key_events -->
			<li
				id="{id}-{index}"
				role="option"
				aria-selected={index === active}
				onmousedown={(event) => event.preventDefault()}
				onclick={() => pick(option)}
			>
				{option.name}
			</li>
		{/each}
	</ul>
	<p role="status" class={open ? 'visually-hidden' : 'hint'}>{message}</p>
	{#if error}<p class="error" id="{id}-error">{error}</p>{/if}
</div>

<style>
	.field {
		position: relative;
	}
	ul {
		position: absolute;
		z-index: 1;
		top: 4.5rem;
		inset-inline: 0;
		padding: 0.25rem;
		border-radius: var(--radius);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	li {
		display: flex;
		align-items: center;
		min-height: 2.75rem;
		padding: 0.25rem 0.75rem;
		border-radius: var(--radius-small);
		cursor: pointer;
	}
	li:hover,
	li[aria-selected='true'] {
		background: var(--fill-strong);
	}
	li[aria-selected='true'] {
		outline: 2px solid var(--accent);
		outline-offset: -2px;
	}
	.hint,
	.error {
		font-size: 0.875rem;
	}
	.hint {
		color: var(--muted);
	}
	.hint:empty {
		display: none;
	}
	.error {
		color: var(--danger);
	}
</style>
