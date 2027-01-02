<script module lang="ts">
	import type { FormField } from '#lib/server/records/pages.js';
	export type RecordData = { record: { text: string }; form: (FormField & { options?: { value: string; label: string }[] })[]; links: { href: string; label: string }[] };
</script>

<script lang="ts">
	import NoteText from '#lib/note/NoteText.svelte';

	/** What a place or a person holds, for its page and for the panel beside the list. */
	let { data, without = '' }: { data: RecordData; without?: string } = $props();
	const { record } = $derived(data);
	const summary = $derived(data.form.find((f) => f.name === 'summary')?.value);
	const ingredients = $derived(data.form.find((f) => f.name === 'ingredients'));
	const picture = $derived(data.form.find((f) => f.type === 'picture')?.value);
	/** The host of a web address, or nothing for a value that is none, such as an imported one. */
	const hostOf = (value: string) => (/^https?:/i.test(value) ? (URL.parse(value)?.hostname ?? '') : '');
	/** A map shows a position better than its two numbers, which stay in the form. */
	const facts = $derived(data.form.filter((f) => f.value && f !== ingredients && f.name !== 'summary' && f.type !== 'point' && f.type !== 'picture' && f.name !== without));
</script>

{#if picture}
	<img class="cover" src="/api/life/pictures/{picture}" width="960" height="540" alt="" decoding="async" />
{/if}

{#if summary}<p class="words">{summary}</p>{/if}

{#if facts.length}
	<dl class="panel detail">
		{#each facts as { name, label, type, value, options } (name)}
			<div>
				<dt>{label}</dt>
				<dd>{#if type === 'address' && hostOf(value)}<a href={value} rel="noreferrer">{hostOf(value)}</a>{:else}{(options?.find((o) => o.value === value)?.label ?? value).replaceAll('\n', ', ')}{/if}</dd>
			</div>
		{/each}
	</dl>
{/if}

{#if data.links.length}
	<p class="actions">{#each data.links as { href, label } (href)}<a class="button" {href} rel="noreferrer">{label}</a>{/each}</p>
{/if}

{#if ingredients?.value}
	<section class="panel block">
		<h2>Ingredients</h2>
		<NoteText of={ingredients.value} />
	</section>
{/if}

{#if record.text.trim()}
	<section class="panel block">
		{#if ingredients}
			<h2>Steps</h2>
			<NoteText of={record.text} />
		{:else}
			<h2>Note</h2>
			<p class="note">{record.text.trim()}</p>
		{/if}
	</section>
{/if}

<style>
	.cover {
		width: 100%;
		height: auto;
		max-height: 24rem;
		object-fit: cover;
		border-radius: var(--radius);
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	dl {
		margin: 0;
	}
	dt {
		color: var(--muted);
		font-size: 0.8125rem;
	}
	dd {
		margin: 0;
		overflow-wrap: anywhere;
	}
	.detail {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(10rem, 45%), 1fr));
		gap: 1.25rem 1.5rem;
	}
	.words,
	.note {
		max-width: 42rem;
		overflow-wrap: anywhere;
	}
	.note {
		white-space: pre-wrap;
	}
</style>
