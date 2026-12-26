<script lang="ts">
	import { onDestroy } from 'svelte';
	import type { HTMLInputAttributes } from 'svelte/elements';

	type Props = {
		label: string;
		value: string;
		/** Saves the text. The answer is the reason why it was not saved, or null. */
		onsave: (value: string) => Promise<string | null>;
		readonly?: boolean;
		long?: boolean;
		/** Looks like the text around it, for a title. */
		plain?: boolean;
		hideLabel?: boolean;
		input?: HTMLInputAttributes;
	};
	let { label, value, onsave, readonly = false, long = false, plain = false, hideLabel = false, input = {} }: Props = $props();
	const id = $props.id();

	/** What the owner typed and the server has not stored yet. It stays when a save fails. */
	let draft = $state<string>();
	let started = '';
	let error = $state('');

	function edit(event: Event) {
		if (draft === undefined) started = value;
		draft = (event.currentTarget as HTMLInputElement).value;
		error = '';
	}
	async function commit() {
		if (draft === undefined) return;
		const text = draft;
		if (text === value) {
			draft = undefined;
			error = '';
			return;
		}
		if (value !== started) {
			started = value;
			error = `This was changed to “${value}” in the meantime. Save again to replace it.`;
			return;
		}
		const problem = await onsave(text);
		// More text may have been typed while the save was on its way.
		if (problem) error = problem;
		else if (draft === text) draft = undefined;
	}
	function keydown(event: KeyboardEvent) {
		if (event.key === 'Enter' && !event.isComposing && (!long || event.metaKey || event.ctrlKey)) {
			event.preventDefault();
			void commit();
		}
	}
	onDestroy(() => void commit());
	const common = $derived({
		id,
		readonly,
		'aria-invalid': error ? ('true' as const) : undefined,
		'aria-describedby': error ? `${id}-error` : undefined
	});
</script>

<div class={['field', { plain }]}>
	<label for={id} class={{ 'visually-hidden': hideLabel }}>{label}</label>
	{#if long}
		<textarea class="input" rows="2" maxlength="100000" placeholder={input.placeholder} {...common} value={draft ?? value} oninput={edit} onblur={commit} onkeydown={keydown}></textarea>
	{:else}
		<input class="input" autocomplete="off" maxlength="200" {...input} {...common} value={draft ?? value} oninput={edit} onblur={commit} onkeydown={keydown} />
	{/if}
	{#if error}<p class="error small" id="{id}-error" role="alert">{error}</p>{/if}
</div>

<style>
	.input {
		border-color: transparent;
		background: var(--fill);
		transition: background-color var(--quick);
	}
	.input:hover:not(:read-only) {
		background: var(--fill-strong);
	}
	.input:focus {
		background: var(--surface);
		outline: 2px solid var(--accent);
		outline-offset: -1px;
	}
	.input[aria-invalid] {
		border-color: var(--danger);
	}
	.error {
		color: var(--danger);
	}
	.plain {
		font: inherit;
	}
	.plain .input {
		width: calc(100% + 1rem);
		min-height: var(--target);
		margin-inline: -0.5rem;
		padding: 0.125rem 0.5rem;
		font: inherit;
	}
	.plain .input:not(:focus, :hover) {
		background: none;
	}
</style>
