<script lang="ts">
	import { formatDay } from '#lib/finance-format.js';
	import type { CardOf } from '#lib/server/life/cards.js';
	import { formatTime } from '#lib/overview-time.js';
	import { counted } from '#lib/ui/text.js';

	let { card }: { card: CardOf<'system'> } = $props();
	const STATES = { ok: '', old: 'Old data', missing: 'No data yet', unreadable: 'Not readable' };
</script>

{#if card.matters.length}
	<ul class="rows" role="list">
		{#each card.matters as { title, detail, href } (title)}
			<li class="opens"><a class="name" {href}>{title}</a>{#if detail}<p class="facts">{detail}</p>{/if}</li>
		{/each}
	</ul>
{/if}
{#if card.unread.length}
	<section>
		<h3>Not up to date</h3>
		<p class="small muted">Cards that use this can be incomplete. <code>web/push-snapshots</code> on the Mac sends new data.</p>
		<ul class="small" role="list">
			{#each card.unread as { label, href, state, at } (label)}
				<li><a {href}>{label}</a> · {STATES[state]}{at === null ? '' : ` from ${formatTime(at)}`}</li>
			{/each}
		</ul>
	</section>
{/if}
{#if card.affected.length}
	<details>
		<summary>Projects with security findings <span class="muted">{card.affected.length}</span></summary>
		<ul class="small" role="list">
			{#each card.affected as project (project.name)}
				<li>
					<b>{#if project.href}<a href={project.href}>{project.name}</a>{:else}{project.name}{/if}</b> · {counted(project.count, 'finding')}{project.due ? ` · next task due ${formatDay(project.due)}` : ''}
					{#each project.issues as issue, i (i)}
						<p class="muted">{issue.name} {issue.version} · {issue.vuln} · {issue.severity}{issue.urgent ? ' · urgent' : ''}</p>
					{/each}
					{#if project.count > project.issues.length}<p class="muted">Some findings lack package details.</p>{/if}
				</li>
			{/each}
		</ul>
		<p><a href="/security">Review security findings</a></p>
	</details>
{/if}

<style>
	section,
	details ul {
		display: grid;
		gap: 0.5rem;
	}
	section li {
		line-height: 1.75rem;
	}
	summary {
		line-height: var(--target);
		cursor: pointer;
	}
</style>
