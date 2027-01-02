<script lang="ts">
	import { goto, refreshAll } from '$app/navigation';
	import { send } from '#lib/records/send.js';
	import Undo from '#lib/records/Undo.svelte';
	import { matcher } from '#lib/ui/filter.js';
	import type { ReadingMatch } from '#lib/server/reading/compare.js';
	import type { PageData } from './$types.js';

	type Entry = PageData['entries'][number];
	let { entry, options, against }: { entry: Entry; options: PageData['options']; against: string } = $props();
	const { record, comparison, info } = $derived(entry);
	const { fields, id } = $derived(record);
	const repo = $derived(fields.key.startsWith('github:') ? fields.key.slice(7) : '');
	const from = $derived('reading:' + id);
	const graph = $derived('/explore?scope=technology&at=' + encodeURIComponent(from));
	let busy = $state(false);
	let message = $state('');
	let batch = $state('');
	let choice = $derived(against);
	let query = $state('');
	const choices = $derived.by(() => {
		const match = matcher(query);
		return options.filter((o) => o.id !== comparison.known?.id && match(o.name, o.area));
	});
	const day = (s?: string) => s?.slice(0, 10) || 'unknown';
	const editFor = (target: string) => entry.edits.find((e) => e.to === target);
	async function connect(to: string, active: boolean) {
		if (busy) return;
		busy = true;
		const old = editFor(to);
		const answer = await send('POST', '/api/explore', { from, to, relation: 'about', active, revision: old?.revision ?? 0 });
		message = 'problem' in answer ? answer.problem : active ? 'Connected in Explore.' : old?.active ? 'Connection removed.' : 'Suggestion hidden.';
		batch = '';
		if (!active && to === against && 'done' in answer) await goto('/reading?at=' + encodeURIComponent(id), { reset: false });
		await refreshAll();
		busy = false;
	}
	async function fetchInfo() {
		if (busy) return;
		busy = true;
		const answer = await send('POST', '/api/reading/metadata', { id, revision: record.revision });
		message = 'problem' in answer ? answer.problem : 'Requested.';
		batch = '';
		await refreshAll();
		busy = false;
	}
	let draft = $state<{ title: string; why: string; revision: string }>();
	let title = $derived(draft?.title ?? record.name);
	let why = $derived(draft?.why ?? fields.reason);
	function remember() {
		draft = { title, why, revision: draft?.revision ?? record.revision };
	}
	async function revise(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		busy = true;
		const changed = await send<{batch: string}>('PATCH', '/api/records/reading/' + encodeURIComponent(id), {
			revision: draft?.revision ?? record.revision, name: title.trim(), values: { reason: why.trim() }
		});
		batch = 'done' in changed ? changed.done.batch : '';
		message = 'problem' in changed ? changed.problem : 'Saved.';
		busy = false;
		if ('done' in changed) draft = undefined;
		await refreshAll();
	}
</script>

{#snippet facts(match: ReadingMatch)}
	<div class="block match">
		<div class="row"><a class="name" href={match.href}>{match.name}</a>
			<span class="facts">
				{#if match.verdict}{match.proposed ? 'Proposed' : 'Verdict'} · {match.verdict}{/if}
				{#if match.starred}<span>Starred</span>{/if}
				{#if match.radar}<span>Radar · {match.radar}</span>{/if}
			</span>
		</div>
		<p class="muted small">{match.evidence.join(' · ')}</p>
		{#if match.use}<p>{match.use}</p>{/if}
		{#if match.because}<p class="small">{match.because}</p>{/if}
		{#if match.projects.length}<p class="small"><strong>Used by</strong> {match.projects.join(', ')}</p>{/if}
		<p class="facts">
			{#if match.installed}<span>Installed · {match.installed}</span>{:else if !match.projects.length}<span>No recorded use</span>{/if}
			<span class={{ urgent: match.urgent }}>{match.findings === null ? 'Findings unknown' : `${match.findings} security finding${match.findings === 1 ? '' : 's'}`}</span>
			{#if match.language}<span>{match.language}</span>{/if}
			{#if match.license}<span>{match.license}</span>{/if}
			{#if match.archived}<span>Archived</span>{/if}
			{#if match.pushed_at}<span>Last push {day(match.pushed_at)}</span>{/if}
		</p>
		{#if match.node && fields.status !== 'dismissed' && !editFor(match.node)?.active}
			<div class="choices">
				<button class="button" disabled={busy} onclick={() => connect(match.node, true)}>Connect to {match.name}</button>
			{#if !editFor(match.node) && match !== comparison.known}<button class="button quiet" disabled={busy} onclick={() => connect(match.node, false)}>Not related</button>{/if}
			</div>
		{/if}
	</div>
{/snippet}

<section class="block" aria-label="Comparison">
	<h2>{record.name}</h2>
	<div class="choices">
		<a class="button primary" href={fields.url} rel="noreferrer" target="_blank">Open {entry.host}</a>
		{#if fields.status !== 'dismissed' && !entry.loose}<a class="button" href={graph}>Show in graph</a>{/if}
	</div>
	<details>
		<summary>Title and reason · {fields.captures.length} {fields.captures.length === 1 ? 'save' : 'saves'}</summary>
		<form class="block" method="post" aria-label="Edit link" onsubmit={revise} oninput={remember}>
			<label class="field"><span class="label">Title</span><input name="name" required class="input" bind:value={title}/></label>
			<label class="field"><span class="label">Reason</span><textarea name="reason" class="input" bind:value={why}></textarea></label>
			{#if draft && draft.revision !== record.revision}
				<p>This entry changed elsewhere. Copy your edits before reloading.</p>
				<button class="button" type="button" onclick={() => draft = undefined}>Reload entry</button>
			{:else}
				<button class="button" type="submit" disabled={busy}>Update link</button>
			{/if}
		</form>
		{#each fields.captures as capture}
			<p class="small"><a href={capture.url} rel="noreferrer" target="_blank">{capture.name}</a> · {capture.source} · {day(capture.saved_at)}{capture.reason ? ' · ' + capture.reason : ''}
				{#if capture.commit_url} · <a href={capture.commit_url} rel="noreferrer" target="_blank">Source commit</a>{/if}
			</p>
		{/each}
		{#if record.text}<p class="small">{record.text}</p>{/if}
	</details>
	<Undo bind:message bind:batch />
	{#if repo && !entry.privateRepo && fields.status !== 'dismissed'}
		{#if info}
			<p>{info.description}</p>
			<p class="facts">GitHub · {day(info.fetched_at)} · {info.language || 'Language unknown'} · {info.license || 'Licence unknown'} · {info.archived ? 'Archived' : 'Last push ' + day(info.pushed_at)}</p>
		{/if}
		{#if entry.pending}
			<p class="notice">Waiting for the next Mac sync. <button class="button quiet" onclick={() => refreshAll()}>Refresh</button></p>
		{:else}
			{#if entry.failed}<p class="notice">The Mac could not read this public repository. Your link is saved.</p>{/if}
			<p class="muted small">If you request details, your Mac will send only the repository name to GitHub.</p>
			<div class="choices">
				<button class="button" disabled={busy} onclick={fetchInfo}>{entry.failed ? 'Retry' : info ? 'Refresh' : 'Get'} GitHub details</button>
				<a href={'sjel://radar?url=' + encodeURIComponent('https://github.com/' + repo)}>Add to Radar on Mac…</a>
			</div>
		{/if}
	{/if}
	{#if fields.status !== 'dismissed'}
		{#each entry.edits.filter((e) => e.active) as e}
			<div class="row">
				<a href={'/explore?scope=technology&at=' + encodeURIComponent(e.to)}>Connected · {e.name}</a>
				<button class="button quiet" disabled={busy} onclick={() => connect(e.to, false)}>Disconnect</button>
			</div>
		{/each}
	{/if}
	{#if entry.loose}
		<p class="muted small">Keep this link to compare it with your tools and to see it in Explore.</p>
	{:else}
	{#if comparison.known}
		<h3>In your inventory</h3>
		{@render facts(comparison.known)}
	{/if}
	<h3>{fields.kind === 'tool' ? 'Compare with' : 'Related tools'}</h3>
	{#if options.length}
		<form method="get" action="/reading" class="picker" aria-label="Choose a comparison" onsubmit={(e) => {
			e.preventDefault();
			void goto('/reading?' + new URLSearchParams({at: id, against: choice}), { reset: false });
		}}>
			<input type="hidden" name="at" value={id}/>
			<input class="input" type="search" aria-label="Find a tool" placeholder="Find a tool or area…" bind:value={query}
				oninput={() => choice = ''} />
			<select class="input" aria-label="Tool in your inventory" name="against" bind:value={choice}>
				<option value="">Best matches</option>
				{#each choices as option}
					<option value={option.id}>{option.name}{option.usage ? ' · ' + option.usage : ''}</option>
				{/each}
			</select>
			{#if !choices.length}<p class="small">No tool matches your search.</p>{/if}
			<button class="button" type="submit">Compare tools</button>
		</form>
	{/if}
	{#each comparison.alternatives as other, i}
		{@render facts(other)}
		{#if i === 0 && comparison.trial}
			<div class="trial block">
				{#each comparison.differences as text}<p class="small">{text}</p>{/each}
				<p><strong>Try this</strong> · {comparison.trial}</p>
			</div>
		{/if}
	{:else}
		<p class="muted">No matching alternative yet. Name a tool or describe the job in the reason.</p>
	{/each}
	{#if entry.edits.some((e) => !e.active) && fields.status !== 'dismissed'}
		<details><summary>Hidden connections</summary>
			{#each entry.edits.filter((e) => !e.active) as e}
				<button class="button" disabled={busy} onclick={() => connect(e.to, true)}>Connect to {e.name}</button>
			{/each}
		</details>
	{/if}
	{/if}
	{#if /^[0-9a-f-]{36}$/i.test(id)}
		<details><summary>Save to Library on Mac</summary>
			<p class="small">Preview a bookmark from the repository folder. Replace the topic with an existing one. Add <code>--write</code> to save.</p>
			<code>web/record bookmark {id} --topic "Existing topic"</code>
		</details>
	{/if}
	{#if !entry.loose}<p class="facts"><a href="/tools">Tool inventory</a> {day(comparison.stackAt)} · <a href="/tools/repositories">Repositories</a> {day(comparison.starsAt)}</p>{/if}
</section>

<style>
	section { gap: .875rem; }
	.choices, .picker { display: flex; align-items: center; flex-wrap: wrap; gap: .5rem; }
	.picker select { flex: 1 1 12rem; }
	.match { border-block-start: 1px solid var(--line); padding-block-start: .75rem; }
	summary { font-weight: 500; cursor: pointer; padding-block: .625rem; }
	details p { margin-block-start: .75rem; }
	.urgent { color: var(--danger); }
	.trial { background: var(--accent-soft); padding: var(--inset); border-radius: var(--radius-small); }
</style>
