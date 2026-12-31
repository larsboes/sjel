<script lang="ts">
	import { formatTime } from '#lib/overview-time.js';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { counted } from '#lib/ui/text.js';

	type Entry = CardOf<'seen'>['entries'][number];
	type Props = { since: string; entries: Entry[]; first?: boolean; /** Only what got done, without its edits. */ finished?: boolean };
	let { since, entries, first = false, finished = false }: Props = $props();
	const LIMIT = 6;
</script>

{#snippet list(rows: Entry[])}
	<ul class="rows" role="list">
		{#each rows as entry, i (i)}
			<li class={{ opens: !!entry.href }}>
				{#if entry.href}<a class="name" href={entry.href}>{entry.title}</a>{:else}<b class="name">{entry.title}</b>{/if}
				<p class="facts">
					<span>{entry.kind}</span><span>{formatTime(Date.parse(entry.at))}</span>
					{#if !finished && entry.edits > 1}<span>{counted(entry.edits, 'edit')}</span>{/if}
				</p>
				{#if !finished}<p class="small">{entry.detail}</p>{/if}
			</li>
		{/each}
	</ul>
{/snippet}

<p class="muted">
	{#if entries.length}{finished ? `${entries.length} finished` : counted(entries.length, 'change')} since {formatTime(Date.parse(since))}{first ? ', the last seven days' : ''}.
	{:else}Nothing changed since {formatTime(Date.parse(since))}.{/if}
	{#if !finished}Marking the week as reviewed starts the next one from here.{/if}
</p>
{#if entries.length}{@render list(entries.slice(0, LIMIT))}{/if}
{#if entries.length > LIMIT}
	<details>
		<summary>{entries.length - LIMIT} more</summary>
		{@render list(entries.slice(LIMIT))}
	</details>
{/if}

<style>
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
</style>
