<script lang="ts">
	import type { Snippet } from 'svelte';
	import { goto, refreshAll } from '$app/navigation';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import type { RecordContext } from '#lib/server/explore/neighbors.js';
	import type { FormField } from '#lib/server/records/pages.js';
	import type { SharedRecord } from '#lib/server/records/store.js';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import RecordFacts from './RecordFacts.svelte';
	import RecordForm from './RecordForm.svelte';

	type Props = {
		data: {
			kind: string;
			title: string;
			one: string;
			many: string;
			record: SharedRecord;
			form: FormField[];
			stored: { name: string; value: string }[];
			links: { href: string; label: string }[];
			editable: boolean;
			ontology?: RecordContext;
		};
		/** What the owner can do here without the form. */
		lead?: Snippet<[Saved]>;
		/** The field that `lead` shows already. */
		without?: string;
	};
	let { data, lead, without }: Props = $props();
	const { record } = $derived(data);
	let sheet = $state<ReturnType<typeof RecordForm>>();
	const saved = new Saved();
	async function edited(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto(`/${data.kind}`, { state: { deleted: { name: result.name, batch: result.batch } } });
		[saved.message, saved.batch] = [result.batch ? 'Saved.' : 'Nothing was different.', result.batch];
		await refreshAll();
	}
</script>

<svelte:head><title>{record.name} · {data.title} · Sjel</title></svelte:head>

<div class="block">
	<p><a class="back" href="/{data.kind}">{data.title}</a></p>
	{#if data.ontology}<OntologyTrail context={data.ontology} mode="crumbs" />{/if}
	<div class="page-head">
		<h1>{record.name}</h1>
		{#if data.editable}<button type="button" class="button" onclick={() => sheet?.open()}>Edit</button>{/if}
	</div>
	{#if !data.editable}<p class="muted small">Read-only, because the vault still owns the {data.many}. Change the note in the vault.</p>{/if}
	{#if data.editable}{@render lead?.(saved)}{/if}
</div>

<RecordFacts {data} without={data.editable ? without : ''} />

{#if data.ontology}<OntologyTrail context={data.ontology} />{/if}

<details>
	<summary>Everything stored</summary>
	<dl class="stored">
		{#each data.stored as { name, value } (name)}<div><dt>{name}</dt><dd>{value || '(empty)'}</dd></div>{/each}
	</dl>
</details>

<Notice {saved} />
{#if data.editable}
	{#key record.id}<RecordForm bind:this={sheet} kind={data.kind} one={data.one} form={data.form} {record} saved={edited} />{/key}
{/if}

<style>
	.back {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	h1 {
		min-width: 0;
		overflow-wrap: anywhere;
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
	summary {
		width: fit-content;
		line-height: var(--target);
		color: var(--muted);
		cursor: pointer;
	}
	.stored {
		display: grid;
		gap: 0.75rem;
		padding-top: 0.5rem;
		font-size: 0.875rem;
	}
</style>
