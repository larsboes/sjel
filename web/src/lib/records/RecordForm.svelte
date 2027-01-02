<script lang="ts">
	import { untrack } from 'svelte';
	import { shrink, upload } from '#lib/life/picture.js';
	import type { FormField } from '#lib/server/records/pages.js';
	import { send } from './send.js';

	type Existing = { id: string; name: string; revision: string; text: string };
	type Props = {
		kind: string;
		/** One record, such as `person`. */
		one: string;
		/** `suggest` are values that the owner can choose or replace. `options` are the only ones, with their names. */
		form: (FormField & { suggest?: string[]; options?: { value: string; label: string }[] })[];
		/** Values of a new record that the page knows already. */
		preset?: Record<string, string>;
		/** Without it the form makes a new record. */
		record?: Existing;
		/** The text and the end of the record belong to a note, so the form leaves them out. */
		hasNote?: boolean;
		/** The records that a new one with this name may repeat. It is only a hint. */
		alike?: (name: string) => { name: string; href: string }[];
		saved: (result: { id: string; name: string; batch: string; deleted: boolean }) => void;
	};
	let { kind, one, form, preset = {}, record, hasNote = false, alike, saved }: Props = $props();

	/** One page can hold two forms, such as a project and its new task. */
	const uid = $props.id();
	let dialog: HTMLDialogElement;
	let picture = $state<HTMLInputElement>();
	let start = $state<Record<string, string>>({});
	let values = $state<Record<string, string>>({});
	let name = $state('');
	let text = $state('');
	let from = $state<Existing | undefined>(untrack(() => record));
	let id = '';
	let problem = $state('');
	let busy = $state(false);
	let deleting = $state(false);

	/** The form keeps the revision it was opened with, so a refresh behind it cannot hide a newer value. */
	export function open(named = '') {
		start = Object.fromEntries(form.map((f) => [f.name, f.value]));
		values = { ...start, ...(record ? {} : preset) };
		from = record;
		name = record?.name ?? named;
		text = record?.text ?? '';
		// A second try after a lost answer sends the same ID, so it cannot make the record twice.
		id = record?.id ?? crypto.randomUUID();
		problem = '';
		if (picture) picture.value = '';
		deleting = false;
		dialog.showModal();
	}

	const repeats = $derived(from || !alike ? [] : alike(name));

	const isList = (type: FormField['type']) => type === 'words' || type === 'list' || type === 'days';
	function changes(): Record<string, unknown> {
		const changed = form.filter((f) => (values[f.name] ?? '').trim() !== f.value.trim() || start[f.name] !== f.value);
		return Object.fromEntries(changed.map((f) => [f.name, isList(f.type) ? (values[f.name] ?? '').split('\n') : (values[f.name] ?? '')]));
	}

	async function run(method: 'POST' | 'PATCH' | 'DELETE', path: string, body: object) {
		if (busy) return;
		busy = true;
		const answer = await send<{ batch: string }>(method, path, body);
		busy = false;
		if ('problem' in answer) {
			problem = answer.problem;
			return;
		}
		dialog.close();
		saved({ id, name: name.trim(), batch: answer.done.batch, deleted: method === 'DELETE' });
	}
	const path = $derived(`/api/records/${kind}`);
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		const file = picture?.files?.[0];
		if (file) {
			busy = true;
			const image = await shrink(file);
			const stored = image ? await upload(image) : { problem: 'Choose a picture that this browser can read.' };
			busy = false;
			if ('problem' in stored) {
				problem = stored.problem;
				return;
			}
			values.picture = stored.id;
		}
		if (!from) return run('POST', path, { id, name, values: changes(), text });
		return run('PATCH', `${path}/${encodeURIComponent(id)}`, {
			revision: from.revision,
			values: changes(),
			...(name.trim() === from.name ? {} : { name }),
			...(text === from.text ? {} : { text })
		});
	}
	const remove = () => run('DELETE', `${path}/${encodeURIComponent(id)}`, { revision: from!.revision });

	const upper = (word: string) => word.charAt(0).toUpperCase() + word.slice(1);
	const TYPES: Partial<Record<FormField['type'], string>> = { date: 'date', time: 'time', moment: 'datetime-local', address: 'url' };
</script>

<dialog bind:this={dialog} class="sheet" aria-labelledby="{uid}-title" oncancel={(event) => { if (busy) event.preventDefault(); }}>
	<form onsubmit={save}>
		<h2 id="{uid}-title">{from ? `Edit ${from.name}` : `New ${one}`}</h2>
		<div class="field">
			<label for="{uid}-name">Name</label>
			<input id="{uid}-name" class="input" maxlength="200" autocomplete="off" required bind:value={name} />
			{#if alike}
				<p class="small muted" role="status">{#if repeats.length}Similar: {#each repeats as one, i (one.href)}{i ? ', ' : ''}<a href={one.href}>{one.name}</a>{/each}{/if}</p>
			{/if}
		</div>
		{#each form as field (field.name)}
			{const id = $derived(`${uid}-field-${field.name}`)}
			<div class="field">
				<label for={id}>{field.label}{#if isList(field.type)}, one in each line{/if}</label>
				{#if field.options}
					<select {id} class="input" bind:value={values[field.name]}>
						{#each field.options as { value, label } (value)}<option {value}>{label}</option>{/each}
					</select>
				{:else if field.type === 'choice'}
					<select {id} class="input" bind:value={values[field.name]}>
						{#each [...new Set([...(field.choices ?? []), field.value])] as option (option)}
							<option value={option}>{option ? upper(option) : 'Not set'}</option>
						{/each}
					</select>
				{:else if field.type === 'picture'}
					<input {id} name={field.name} class="input" type="file" accept="image/*" disabled={busy} bind:this={picture} />
					{#if values[field.name]}
						<button type="button" class="button quiet" disabled={busy} onclick={() => {
							values[field.name] = '';
							if (picture) picture.value = '';
						}}>Remove picture</button>
					{/if}
				{:else if field.type === 'long' || isList(field.type)}
					<textarea {id} class="input" rows="2" bind:value={values[field.name]}></textarea>
				{:else}
					<input
						{id}
						class="input"
						type={field.type === 'date' && field.value && !/^\d{4}-\d\d-\d\d$/.test(field.value) ? 'text' : (TYPES[field.type] ?? 'text')}
						inputmode={field.type === 'whole' ? 'numeric' : field.type === 'number' ? 'decimal' : undefined}
						autocomplete="off"
						list={field.suggest ? `${id}-list` : undefined}
						bind:value={values[field.name]}
					/>
					{#if field.suggest}<datalist id="{id}-list">{#each field.suggest as option (option)}<option value={option}></option>{/each}</datalist>{/if}
				{/if}
			</div>
		{/each}
		{#if !hasNote}
			<div class="field">
				<label for="{uid}-text">{kind === 'recipes' ? 'Steps' : 'Note'}</label>
				<textarea id="{uid}-text" class="input" rows="6" bind:value={text}></textarea>
			</div>
		{/if}
		<footer>
			{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
			{#if deleting}
				<p>Delete this {one}? You can undo it right after.</p>
				<button type="button" class="button danger" disabled={busy} onclick={remove}>Delete</button>
				<button type="button" class="button" onclick={() => (deleting = false)}>Keep</button>
			{:else}
				<button class="button primary" disabled={busy}>Save</button>
				<button type="button" class="button" onclick={() => dialog.close()}>Cancel</button>
				{#if from && !hasNote}<button type="button" class="button danger end" onclick={() => (deleting = true)}>Delete…</button>{/if}
			{/if}
		</footer>
	</form>
</dialog>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.875rem;
		padding: 1.25rem 1.25rem 0;
	}
	textarea {
		field-sizing: content;
		max-height: 24rem;
		resize: vertical;
	}
	footer {
		position: sticky;
		bottom: 0;
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		margin-inline: -1.25rem;
		padding: 0.75rem 1.25rem calc(0.75rem + env(safe-area-inset-bottom));
		background: var(--surface);
	}
	footer p {
		flex: 1 0 100%;
	}
	.end {
		margin-left: auto;
	}
</style>
