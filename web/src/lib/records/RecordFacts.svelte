<script module lang="ts">
	import type { FormField } from '#lib/server/records/pages.js';
	export type RecordData = { record: { text: string }; form: FormField[]; links: { href: string; label: string }[] };
</script>

<script lang="ts">
	/** What a place or a person holds, for its page and for the panel beside the list. */
	let { data }: { data: RecordData } = $props();
	const { record } = $derived(data);
	const summary = $derived(data.form.find((f) => f.name === 'summary')?.value);
	/** The host of a web address, or nothing for a value that is none, such as an imported one. */
	const hostOf = (value: string) => (/^https?:/i.test(value) ? (URL.parse(value)?.hostname ?? '') : '');
	const facts = $derived(data.form.filter((f) => f.value && f.name !== 'summary'));
</script>

{#if summary}<p class="words">{summary}</p>{/if}

{#if facts.length}
	<dl class="panel detail">
		{#each facts as { name, label, type, value } (name)}
			<div>
				<dt>{label}</dt>
				<dd>{#if type === 'address' && hostOf(value)}<a href={value} rel="noreferrer">{hostOf(value)}</a>{:else}{value.replaceAll('\n', ', ')}{/if}</dd>
			</div>
		{/each}
	</dl>
{/if}

{#if data.links.length}
	<p class="actions">{#each data.links as { href, label } (href)}<a class="button" {href} rel="noreferrer">{label}</a>{/each}</p>
{/if}

{#if record.text.trim()}
	<section class="panel block">
		<h2>Note</h2>
		<p class="note">{record.text.trim()}</p>
	</section>
{/if}

<style>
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
