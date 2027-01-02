<script lang="ts">
	import { clock } from '#lib/projects/clock.js';
	import { checksText, sessionsOf, type Live } from '#lib/projects/live.js';
	import type { Repository } from '#lib/server/activity/schema.js';
	import { formatAge } from '#lib/overview-time.js';
	import { counted } from '#lib/ui/text.js';
	import LiveAge from './LiveAge.svelte';
	import Pulse from './Pulse.svelte';

	/** What happens in the repositories of a project, with the titles of the sessions. */
	let { of, live }: { of: Repository[]; live: Live } = $props();
</script>

{#snippet session({ name, title, works, state, at }: ReturnType<typeof sessionsOf>['open'][number])}
	<li class="row">
		<span><Pulse tone={works ? 'runs' : ''} />{title || `A session of ${name}`}</span>
		<span class="facts"><span>{name}{state && ` ${state}`}</span><span>{formatAge(at, clock.now)}</span></span>
	</li>
{/snippet}

{#if of.length}
	<section class="block" id="activity">
		<h2>Activity</h2>
		<LiveAge of={live} />
		{#each of as repository (repository.path)}
			{const sessions = $derived(sessionsOf(repository.agents, live.at, clock.now))}
			{const checks = $derived(checksText(repository, clock.now))}
			{const local = $derived([repository.changed && counted(repository.changed, 'changed file'), repository.ahead && `${counted(repository.ahead, 'commit')} not pushed`].filter(Boolean))}
			{#if of.length > 1}<h3>{repository.path}</h3>{/if}
			<ul class="rows" role="list">
				{#each sessions.open as one, i (i)}{@render session(one)}{/each}
				{#if repository.commit}
					<li class="row">
						<span>{repository.commit.subject}</span>
						<span class="facts"><span>Commit {repository.commit.id}</span><span>{formatAge(repository.commit.at, clock.now)}</span></span>
					</li>
				{/if}
				{#if checks}
					<li class={['row', { opens: repository.checks?.url }]}>
						<span><Pulse tone={checks.state === 'running' ? 'runs' : checks.state === 'failed' ? 'failed' : ''} />{#if repository.checks?.url}<a class="name" href={repository.checks.url}>{checks.text}</a>{:else}{checks.text}{/if}</span>
						{#if checks.note}<span class="facts">{checks.note}</span>{/if}
					</li>
				{/if}
				{#if repository.release}
					<li class={['row', { opens: repository.release.url }]}>
						<span>Released {#if repository.release.url}<a class="name" href={repository.release.url}>{repository.release.name}</a>{:else}{repository.release.name}{/if}</span>
						<span class="facts">{formatAge(repository.release.at, clock.now)}</span>
					</li>
				{/if}
				{#if local.length}
					<li class="row"><span>{local.join(', ')}</span>{#if repository.branch}<span class="facts">On {repository.branch}</span>{/if}</li>
				{/if}
				{#if sessions.ended.length}
					<li>
						<details>
							<summary class="muted">Earlier sessions <span class="number">{sessions.ended.length}</span></summary>
							<ul class="rows earlier" role="list">{#each sessions.ended as one, i (i)}{@render session(one)}{/each}</ul>
						</details>
					</li>
				{/if}
			</ul>
		{/each}
	</section>
{/if}

<style>
	li,
	h3 {
		overflow-wrap: anywhere;
	}
	h3:not(:first-of-type) {
		margin-top: 0.5rem;
	}
	summary {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		min-height: var(--target);
		/* The row around it has the space already. */
		margin-block: -0.5rem;
		cursor: pointer;
	}
	.earlier {
		margin: 0.5rem calc(-1 * var(--inset)) -0.8125rem;
		background: none;
		box-shadow: none;
	}
</style>
