<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import NoteText from '#lib/note/NoteText.svelte';
	import { send } from '#lib/records/send.js';
	import type { JournalRow } from '#lib/server/journal/views.js';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Write from './Write.svelte';

	let { data } = $props();
	let message = $state('');
	const date = new Intl.DateTimeFormat('en-GB', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' });

	async function takeBack(id: string) {
		const answer = await send('DELETE', '/api/journal', { id });
		message = 'problem' in answer ? answer.problem : '';
		await refreshAll();
	}
</script>

<svelte:head><title>Journal · Sjel</title></svelte:head>

{#snippet rows(list: (JournalRow & { part?: string })[])}
	<ul class="rows" role="list">
		{#each list as { title, href, summary, part } (href)}
			<li class="row opens"><div><a class="name" {href}>{title}</a>{#if part || summary}<p class="small muted">{part || summary}</p>{/if}</div></li>
		{/each}
	</ul>
{/snippet}

<div class="block">
	<h1>Journal</h1>
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
	<Write />
	{#if message}<p role="alert">{message}</p>{/if}
</div>

{#if data.days.length && !data.found}
	<section class="block" aria-label="Last entries">
		{#each data.days as { day, href, entries } (day)}
			{const title = $derived(date.format(new Date(`${day}T12:00:00Z`)))}
			<article class="panel">
				<h2>{#if href}<a {href}>{title}</a>{:else}{title}{/if}</h2>
				{#each entries as { time, blocks, waiting }, i (waiting || i)}
					<div class="entry">
						{#if time}<time class="small muted number" datetime="{day}T{time}">{time}</time>{/if}
						<NoteText of={blocks} />
						{#if waiting}
							<p class="small muted">Waiting for the Mac <button type="button" class="button quiet" onclick={() => takeBack(waiting)}>Take back</button></p>
						{/if}
					</div>
				{/each}
			</article>
		{/each}
	</section>
{/if}

{#if data.count}
	<search class="block">
		<form data-sveltekit-keepfocus data-sveltekit-replacestate>
			<div class="field"><label for="journal-query">Search all {data.count} notes</label><input class="input" type="search" id="journal-query" name="q" value={data.query} /></div>
			<button class="button">Search</button>
		</form>
	</search>
{/if}

{#if data.found}
	<section class="block">
		<h2>Found <span class="count">{data.found.total}</span></h2>
		{#if data.found.rows.length}{@render rows(data.found.rows)}{:else}<p class="muted">No note has all these words.</p>{/if}
		{#if data.found.total > data.found.rows.length}<p class="small muted">The first {data.found.rows.length} are shown.</p>{/if}
		<p><a class="button" href="/journal">Show the whole journal</a></p>
	</section>
{:else if data.count}
	{#if data.shelves.years.length}
		<section class="block" aria-label="Months">
			{#each data.shelves.years as { year, months, review }, i (year)}
				<details name="journal-year" open={i === 0}>
					<summary><strong>{year}</strong> <span class="count">{months.length}</span></summary>
					{#if review}<p class="small"><a href={review}>The year {year}</a></p>{/if}
					{@render rows(months)}
				</details>
			{/each}
		</section>
	{/if}
	{#each [{ label: 'Daily', groups: data.shelves.daily }, { label: 'Weekly', groups: data.shelves.weekly }] as { label, groups } (label)}
		{#if groups.length}
			<details class="block" name="journal-section">
				<summary><strong>{label} notes</strong> <span class="count">{groups.reduce((sum, group) => sum + group.rows.length, 0)}</span></summary>
				{#each groups as { period, rows: list }, i (period)}
					<details name="journal-{label}" open={i === 0}>
						<summary>{period} <span class="count">{list.length}</span></summary>
						{@render rows(list)}
					</details>
				{/each}
			</details>
		{/if}
	{/each}
	{#if data.shelves.reflections.length}
		<details class="block" name="journal-section">
			<summary><strong>Reflections</strong> <span class="count">{data.shelves.reflections.length}</span></summary>
			{@render rows(data.shelves.reflections)}
		</details>
	{/if}
	{#if data.shelves.other.length}
		<details class="block" name="journal-section">
			<summary><strong>Other notes</strong> <span class="count">{data.shelves.other.length}</span></summary>
			{@render rows(data.shelves.other)}
		</details>
	{/if}
{/if}

<style>
	article {
		display: grid;
		gap: 0.75rem;
	}
	.entry {
		display: grid;
		gap: 0.25rem;
	}
	search form {
		display: flex;
		align-items: end;
		gap: 0.75rem;
	}
	search .field {
		flex: 1;
		min-width: 0;
	}
	summary {
		display: flex;
		align-items: center;
		gap: 0.5rem;
	}
	details + details {
		margin-top: 1rem;
	}
	details[open] > summary {
		margin-bottom: 0.75rem;
	}
</style>
