<script lang="ts">
	import { readingLink, readingTitle } from '#lib/reading.js';
	import { send } from '#lib/records/send.js';
	import { refreshAll } from '$app/navigation';

	let { keys, saved }: { keys: string[]; saved: (message: string, batch: string, id: string, complete: boolean) => void } = $props();
	let links = $state('');
	let why = $state('');
	let title = $state('');
	let busy = $state(false);
	let error = $state('');
	let input: HTMLTextAreaElement;
	// Keep the same request after a lost reply. Editing the reason is a new capture.
	const retries = new Map<string, string>();
	const preview = $derived.by(() => {
		const seen = new Set(keys);
		return links.split(/\r?\n/).map((s) => s.trim()).filter(Boolean).map((url) => {
			const link = readingLink(url);
			const known = link && seen.has(link.key);
			if (link) seen.add(link.key);
			return { url, link, known };
		});
	});
	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy) return;
		error = '';
		if (!preview.length || preview.some((entry) => !entry.link)) {
			error = 'Use one public HTTP or HTTPS link per line. Remove credentials and access tokens.';
			input.focus();
			return;
		}
		const rows = preview;
		if (rows.length > 1) title = '';
		busy = true;
		let count = 0, known = 0, last = '', batch = '';
		try {
			for (const { link } of rows) {
				if (!link) break;
				const name = (rows.length === 1 && title.trim()) || readingTitle(link);
				const token = JSON.stringify([link.url, name, why.trim()]);
				const id = retries.get(token) ?? crypto.randomUUID();
				retries.set(token, id);
				const answer = await send<{known: boolean; id: string; batch: string}>('POST', '/api/records/reading',
					{ id, name, values: { url: link.url, reason: why.trim(), source: 'Web' } });
				if ('problem' in answer) {
					error = answer.problem;
					break;
				}
				retries.delete(token);
				known += Number(answer.done.known);
				last = answer.done.id;
				batch = answer.done.batch;
				count++;
			}
			links = rows.slice(count).map((r) => r.url).join('\n');
			if (count === rows.length) {
				why = title = '';
				retries.clear();
			}
			if (count) {
				await refreshAll();
				saved([count > known ? `${count - known} saved` : '', known ? `${known} already in Reading` : ''].filter(Boolean).join(' · '), count === 1 ? batch : '', last, count === rows.length);
			}
		} finally {
			busy = false;
		}
	}
</script>

<form class="panel block" aria-label="Save to Reading" method="post" onsubmit={save}>
	<div class="field">
		<label for="links">Paste links, one per line</label>
		<textarea class="input" id="links" name="links" rows="2" placeholder="https://…" required disabled={busy} inputmode="url"
			autocapitalize="none" autocorrect="off" spellcheck="false" bind:value={links} bind:this={input} oninput={() => error = ''} aria-invalid={!!error} aria-describedby="link-error"></textarea>
	</div>
	{#if preview.length > 1}
		<ul class="small" role="list">
			{#each preview as row}
				<li><strong>{!row.link ? 'Check link' : row.known ? 'Already listed' : row.link.kind}</strong> · {row.link ? readingTitle(row.link) : 'Invalid or private address'}</li>
			{/each}
		</ul>
	{/if}
	{#if preview.length === 1}
		<div class="field"><label for="title">Title (optional)</label><input id="title" class="input" name="title" disabled={busy} maxlength="150" bind:value={title} /></div>
	{/if}
	{#if preview.length}
		<div class="field"><label for="why">Why save {preview.length === 1 ? 'this' : 'these'}? (optional)</label>
			<input id="why" class="input" name="reason" placeholder="Compare with…" disabled={busy} bind:value={why} /></div>
	{/if}
	<div class="row">
		<span role="alert" id="link-error">{error}</span>
		<button class="button primary" type="submit" disabled={busy}>{busy ? 'Saving…' : preview.length > 1 ? `Save ${preview.length} links` : preview[0]?.known ? 'Save again' : 'Save link'}</button>
	</div>
</form>

<style>
	ul { overflow-wrap: anywhere; max-block-size: 15rem; overflow: auto; }
	[role="alert"] { color: var(--danger); }
	.row > span:empty { flex-basis: 0; }
</style>
