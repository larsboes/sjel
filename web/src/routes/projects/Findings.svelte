<script lang="ts">
	import type { FindingGroup } from '#lib/server/projects/workshop.js';
	import Severity from '#lib/ui/Severity.svelte';
	import { counted, someOf } from '#lib/ui/text.js';

	/** The open findings, the repository with the worst one first. With more than one, a repository opens in place. */
	let { of, total }: { of: FindingGroup[]; total: number } = $props();
	const FIRST = 5;
	const uid = $props.id();
</script>

{#snippet rows(items: FindingGroup['items'])}
	<ul class="rows" role="list">
		{#each items as finding, i (i)}
			<li class="row">
				<span>
					{#if finding.url}<a href={finding.url} rel="noreferrer">{finding.vuln}</a>{:else}{finding.vuln}{/if}
					<span class="muted small">{finding.package} {finding.version}{finding.fixed_in.length ? `, fixed in ${someOf(finding.fixed_in)}` : ''}</span>
				</span>
				<span class="facts">{#if finding.urgent}<span class="tag danger">Urgent</span>{/if}<Severity of={finding.severity} /></span>
			</li>
		{/each}
	</ul>
{/snippet}

{#snippet group({ count, items }: FindingGroup)}
	{#if items.length}{@render rows(items.slice(0, FIRST))}{/if}
	{#if items.length > FIRST}
		<details>
			<summary>{counted(items.length - FIRST, 'more finding')}</summary>
			{@render rows(items.slice(FIRST))}
		</details>
	{/if}
	{#if count > items.length}<p class="small muted">{counted(count - items.length, 'finding')} in packages without a technology note. <a href="/security">Open Security</a></p>{/if}
{/snippet}

<section class="block" id="findings">
	<h2>Findings <span class="count">{total}</span></h2>
	{#if of.length === 1}
		{@render group(of[0]!)}
	{:else}
		<div class="panel">
			{#each of as one, i (one.name)}
				<details name="{uid}-findings" open={i === 0}>
					<summary>
						<span class="title">{one.name}</span>
						{#if one.items[0]?.urgent}<span class="tag danger">Urgent</span>{/if}
						<span class="number muted">{one.count}</span>
					</summary>
					{@render group(one)}
				</details>
			{/each}
		</div>
	{/if}
</section>

<style>
	summary {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
		cursor: pointer;
	}
	.title {
		flex: 1;
		min-width: 0;
		overflow-wrap: anywhere;
		font-weight: 550;
	}
	.panel > details + details {
		border-top: 1px solid var(--line);
	}
</style>
