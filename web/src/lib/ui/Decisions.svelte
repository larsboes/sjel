<script lang="ts">
	import { invalidateAll } from '$app/navigation';
	import type { Fix } from '#lib/server/overview/views.js';
	import Severity from './Severity.svelte';

	type Offer = { id: string; label: string; effect: string };
	type Saved = { id: string; evidence: string; answer: string; problem: string | null };
	type Item = {
		id: string;
		target: string;
		title: string;
		why: string;
		command: string;
		urgent: boolean;
		answers?: Offer[];
		evidence?: string;
		saved?: Saved | null;
	};
	type LinkedFix = Fix & { mapHref?: string; packageHref?: string; technology?: string };
	type Props = {
		items: Item[];
		fixes: LinkedFix[];
		/** Allow answering decisions through `/api/decisions/answers`. */
		interactive?: boolean;
	};
	let { items, fixes, interactive = false }: Props = $props();

	let busy = $state('');
	let errors = $state<Record<string, string>>({});

	async function send(item: Item, answer: string | null) {
		if (!item.evidence) return;
		busy = item.id;
		errors = { ...errors, [item.id]: '' };
		try {
			const response = await fetch('/api/decisions/answers', {
				method: 'POST',
				headers: { 'content-type': 'application/json', 'x-sjel': '1' },
				body: JSON.stringify({ id: item.id, evidence: item.evidence, answer })
			});
			const payload = (await response.json().catch(() => ({}))) as { error?: string };
			if (!response.ok) {
				errors = { ...errors, [item.id]: payload.error ?? 'Could not save that answer.' };
				return;
			}
			await invalidateAll();
		} catch {
			errors = { ...errors, [item.id]: 'Could not reach the server.' };
		} finally {
			busy = '';
		}
	}

	const labelFor = (item: Item, id: string) => item.answers?.find((offer) => offer.id === id)?.label ?? id;
</script>

<ol class="rows" role="list">
	{#each items as item (item.id)}
		<li>
			<div class="row">
				<h3>{item.title}</h3>
				<div class="facts">
					{#if item.urgent}<span class="tag danger">Urgent</span>{/if}
					{#if !item.title.includes(item.target)}<span>{item.target}</span>{/if}
				</div>
			</div>
			<p class="muted">{item.why}</p>
			{#if item.command}<p><code>{item.command}</code></p>{/if}
			{#if interactive && item.evidence && item.answers?.length}
				<div class="answer-row">
					{#if item.saved}
						{#if item.saved.problem}
							<p class="notice small">Could not apply <strong>{labelFor(item, item.saved.answer)}</strong>: {item.saved.problem}</p>
						{:else}
							<p class="small">Queued for the Mac: <strong>{labelFor(item, item.saved.answer)}</strong></p>
						{/if}
						<button
							type="button"
							class="button"
							disabled={busy === item.id}
							onclick={() => send(item, null)}
						>
							Take back
						</button>
					{:else}
						{#each item.answers as offer (offer.id)}
							<button
								type="button"
								class="button"
								title={offer.effect || undefined}
								disabled={busy === item.id}
								onclick={() => send(item, offer.id)}
							>
								{offer.label}
							</button>
						{/each}
					{/if}
				</div>
				{#if errors[item.id]}<p class="notice small" role="alert">{errors[item.id]}</p>{/if}
			{/if}
		</li>
	{/each}
	{#each fixes as fix (`${fix.package}@${fix.latest}`)}
		<li>
			<div class="row">
				<h3>
					Update
					{#if fix.packageHref}
						<a href={fix.packageHref}>{fix.package}</a>
					{:else}
						{fix.package}
					{/if}
					from {fix.current} to {fix.latest}
				</h3>
				<div class="facts">
					{#if fix.mapHref}<a class="small" href={fix.mapHref}>Map</a>{/if}
					{#if fix.technology}
						<a class="small" href="/tools/technology/{encodeURIComponent(fix.technology)}">{fix.technology}</a>
					{/if}
					<Severity of={fix.severity} />
				</div>
			</div>
			<p class="muted">{fix.reason}</p>
			<p class="small">
				{#each fix.projects as name, i (name)}{i ? ', ' : ''}<a href="/projects/{name}">{name}</a
					>{/each}
			</p>
		</li>
	{/each}
</ol>

<style>
	li {
		display: grid;
		gap: 0.375rem;
	}
	p {
		max-width: 44rem;
	}
	.answer-row {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
		margin-top: 0.25rem;
	}
</style>
