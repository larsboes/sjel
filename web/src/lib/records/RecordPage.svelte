<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import type { RecordContext } from '#lib/server/explore/neighbors.js';
	import type { FormField } from '#lib/server/records/pages.js';
	import type { SharedRecord } from '#lib/server/records/store.js';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import RecordFacts from './RecordFacts.svelte';
	import RecordForm from './RecordForm.svelte';
	import Undo from './Undo.svelte';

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
	};
	let { data }: Props = $props();
	const { record } = $derived(data);
	let sheet = $state<ReturnType<typeof RecordForm>>();
	let message = $state('');
	let batch = $state('');
	async function saved(result: { batch: string; name: string; deleted: boolean }) {
		if (result.deleted) return goto(`/${data.kind}`, { state: { deleted: { name: result.name, batch: result.batch } } });
		message = result.batch ? 'Saved.' : 'Nothing was different.';
		batch = result.batch;
		await refreshAll();
	}
</script>

<svelte:head><title>{record.name} · {data.title} · Sjel</title></svelte:head>

<div class="block">
	<p><a class="back" href="/{data.kind}">{data.title}</a>
		{#if ['places', 'tasks', 'events'].includes(data.kind)}
			· <a data-sveltekit-reload href="/explore?at={data.kind.slice(0, -1)}:{encodeURIComponent(record.id)}">Connections</a>
		{/if}
	</p>
	{#if data.ontology}<OntologyTrail context={data.ontology} mode="crumbs" />{/if}
	<div class="page-head">
		<h1>{record.name}</h1>
		{#if data.editable}<button type="button" class="button" onclick={() => sheet?.open()}>Edit</button>{/if}
	</div>
	{#if !data.editable}<p class="muted small">Read-only, because the vault still owns the {data.many}. Change the note in the vault.</p>{/if}
	<Undo bind:message bind:batch />
</div>

<RecordFacts {data} />

{#if data.ontology}<OntologyTrail context={data.ontology} />{/if}

<details>
	<summary>Everything stored</summary>
	<dl class="stored">
		{#each data.stored as { name, value } (name)}<div><dt>{name}</dt><dd>{value || '(empty)'}</dd></div>{/each}
	</dl>
</details>

{#if data.editable}
	{#key record.id}<RecordForm bind:this={sheet} kind={data.kind} one={data.one} form={data.form} {record} {saved} />{/key}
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
