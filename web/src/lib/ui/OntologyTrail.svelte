<script lang="ts">
	import { invalidateAll } from '$app/navigation';
	import { send } from '#lib/records/send.js';
	import type { RecordContext } from '#lib/server/explore/neighbors.js';

	/**
	 * Reusable ontology context bar and disclosures for record detail pages:
	 * breadcrumb chain, ownership badge, direct links + inline suggestion confirmation,
	 * schema-driven link creation, and unified activity/undo drawer.
	 */
	let { context, mode = 'full' }: { context: RecordContext; mode?: 'crumbs' | 'full' } = $props();

	const SOURCE_LABEL = {
		record: 'Stored',
		confirmed: 'Confirmed',
		inventory: 'Snapshot',
		found: 'Inferred'
	} as const;

	const endpoint = $derived(context.private ? '/api/records/people/explore' : '/api/explore');

	let busy = $state(false);
	let error = $state('');
	let notice = $state('');
	let ruleIndex = $state(0);
	let targetId = $state('');

	const rule = $derived(context.linkOptions[ruleIndex] ?? null);
	const choices = $derived(rule ? context.targets.filter((t) => t.kind === rule.targetKind) : []);

	async function postLink(from: string, to: string, relation: string, active: boolean, revision: number) {
		if (busy) return;
		busy = true;
		error = '';
		notice = '';
		try {
			const answer = await send<{ revision: number }>('POST', endpoint, { from, to, relation, active, revision });
			if ('problem' in answer) {
				error = answer.problem;
				return;
			}
			notice = active ? 'Link saved.' : 'Link removed.';
			targetId = '';
			await invalidateAll();
		} finally {
			busy = false;
		}
	}

	async function addLink(event: SubmitEvent) {
		event.preventDefault();
		if (!rule || !targetId) return;
		const from = rule.forward ? context.nodeId : targetId;
		const to = rule.forward ? targetId : context.nodeId;
		await postLink(from, to, rule.relation, true, 0);
	}

	async function undoBatch(batch: string) {
		if (busy) return;
		busy = true;
		error = '';
		notice = '';
		try {
			const answer = await send<{ undone: number; kept: number }>('POST', '/api/records/undo', { batch });
			if ('problem' in answer) {
				error = answer.problem;
				return;
			}
			notice = answer.done.undone > 0 ? 'Change undone.' : 'Nothing could be undone.';
			await invalidateAll();
		} finally {
			busy = false;
		}
	}

	const formatDate = (iso: string) => iso.slice(0, 10);
</script>

{#if mode === 'crumbs'}
	{#if context.breadcrumbs.length > 0}
		<nav class="crumbs" aria-label="Ontology path">
			<ol role="list">
				{#each context.breadcrumbs as crumb, i (crumb.id)}
					<li>
						{#if i}<span class="sep" aria-hidden="true">›</span>{/if}
						{#if crumb.href}
							<a href={crumb.href}>{crumb.label}</a>
						{:else}
							<span class="current" aria-current="page">{crumb.label}</span>
						{/if}
					</li>
				{/each}
			</ol>
		</nav>
	{/if}
{:else}
	<section class="ontology card" aria-label="Connections and history">
		<div class="top">
			{#if context.owner}
				<span class="tag">{context.owner === 'app' ? 'App owns' : 'Vault owns'}</span>
			{/if}
			<a class="small" href={context.exploreHref}>Open in Explore</a>
		</div>

		{#if error}<p class="error small" role="alert">{error}</p>{/if}
		{#if notice}<p class="muted small" role="status">{notice}</p>{/if}

		<details open={context.suggestions.length > 0}>
			<summary>
				<span>Connections <span class="muted number">{context.edges.length}</span></span>
				{#if context.suggestions.length > 0}
					<span class="tag warn">{context.suggestions.length} to confirm</span>
				{/if}
			</summary>

			<div class="body">
				{#if context.suggestions.length > 0}
					<ul class="list" role="list" aria-label="Suggested connections">
						{#each context.suggestions as s (`${s.from}:${s.to}:${s.relation}`)}
							<li class="row">
								<span class="meta">
									<span class="label">{s.targetLabel}</span>
									<span class="muted small">{s.label} · Suggested</span>
								</span>
								<span class="actions">
									<button type="button" class="button small" disabled={busy} onclick={() => postLink(s.from, s.to, s.relation, true, s.revision)}>Confirm</button>
									<button type="button" class="button quiet small" disabled={busy} onclick={() => postLink(s.from, s.to, s.relation, false, s.revision)}>Dismiss</button>
								</span>
							</li>
						{/each}
					</ul>
				{/if}

				{#if context.edges.length > 0}
					<ul class="list" role="list">
						{#each context.edges as edge (`${edge.from}:${edge.to}:${edge.relation}`)}
							<li class="row">
								<span class="meta">
									{#if edge.targetHref}
										<a href={edge.targetHref}>{edge.targetLabel}</a>
									{:else}
										<span class="label">{edge.targetLabel}</span>
									{/if}
									<span class="muted small">
										{edge.label}{#if edge.day} · {edge.day}{/if} · {edge.inferred ? 'Suggested' : SOURCE_LABEL[edge.source]}
									</span>
								</span>
								{#if edge.removable}
									<button type="button" class="button quiet small" disabled={busy} onclick={() => postLink(edge.from, edge.to, edge.relation, false, edge.revision)}>Remove</button>
								{/if}
							</li>
						{/each}
					</ul>
				{:else}
					<p class="muted small">No direct links yet.</p>
				{/if}

				{#if context.linkOptions.length > 0}
					<form class="add" onsubmit={addLink}>
						<select class="input small" aria-label="Link type" bind:value={ruleIndex} onchange={() => (targetId = '')}>
							{#each context.linkOptions as option, i (`${option.from}:${option.to}:${option.relation}`)}
								<option value={i}>{option.label} ({option.targetKind})</option>
							{/each}
						</select>
						<select class="input small" aria-label="Target record" bind:value={targetId} disabled={choices.length === 0}>
							<option value="">{choices.length ? `Choose ${rule?.targetKind ?? 'record'}` : 'No matching records'}</option>
							{#each choices as choice (choice.id)}
								<option value={choice.id}>{choice.label}</option>
							{/each}
						</select>
						<button type="submit" class="button small" disabled={!targetId || busy}>Add link</button>
					</form>
				{/if}
			</div>
		</details>

		{#if context.activity.length > 0}
			<details>
				<summary>Activity <span class="muted number">{context.activity.length}</span></summary>
				<div class="body">
					<ul class="list" role="list">
						{#each context.activity as item (item.id)}
							<li class="row">
								<span class="meta">
									{#if item.type === 'record'}
										<span class="label">Record {item.action}</span>
										<span class="muted small">{formatDate(item.changedAt)} · {item.login}</span>
									{:else if item.type === 'link'}
										<span class="label">{item.active ? 'Linked' : 'Unlinked'} · {item.label}</span>
										<span class="muted small">{formatDate(item.changedAt)} · {item.login}</span>
									{:else}
										<span class="label">Revision {item.revision}: {item.summary}</span>
										<span class="muted small">{formatDate(item.changedAt)}</span>
									{/if}
								</span>
								{#if item.type === 'record' && item.canUndo}
									<button type="button" class="button quiet small" disabled={busy} onclick={() => undoBatch(item.batch)}>Undo</button>
								{/if}
							</li>
						{/each}
					</ul>
				</div>
			</details>
		{/if}
	</section>
{/if}

<style>
	.crumbs {
		overflow-x: auto;
		scrollbar-width: none;
		margin-bottom: 0.5rem;
	}
	.crumbs::-webkit-scrollbar {
		display: none;
	}
	.crumbs ol {
		display: flex;
		align-items: center;
		gap: 0.35rem;
		white-space: nowrap;
		font-size: 0.85rem;
		list-style: none;
		padding: 0;
		margin: 0;
	}
	.crumbs li {
		display: inline-flex;
		align-items: center;
		gap: 0.35rem;
	}
	.sep {
		color: var(--muted);
	}
	.current {
		color: var(--muted);
	}
	.ontology {
		display: grid;
		gap: 0.5rem;
		margin-top: 1.5rem;
		padding: 1rem;
	}
	.top {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
	}
	details {
		border-top: 1px solid var(--line);
	}
	summary {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		min-height: var(--target);
		font-weight: 550;
		cursor: pointer;
	}
	.body {
		display: grid;
		gap: 0.75rem;
		padding-bottom: 0.5rem;
	}
	.list {
		display: grid;
		gap: 0;
		list-style: none;
		padding: 0;
		margin: 0;
	}
	.row {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		padding-block: 0.45rem;
		border-top: 1px solid var(--line);
	}
	.meta {
		display: grid;
		gap: 0.1rem;
		min-width: 0;
	}
	.label {
		font-weight: 500;
	}
	.actions {
		display: inline-flex;
		gap: 0.35rem;
	}
	.add {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
		padding-top: 0.5rem;
		border-top: 1px solid var(--line);
	}
	.add select {
		flex: 1 1 10rem;
		min-width: 0;
	}
	.error {
		color: var(--danger);
	}
	.warn {
		color: var(--warn);
	}
</style>
