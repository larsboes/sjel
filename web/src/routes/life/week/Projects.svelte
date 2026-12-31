<script lang="ts">
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { CardOf } from '#lib/server/life/cards.js';

	type Project = CardOf<'projects'>['stuck'][number];
	let { projects, saved }: { projects: Project[]; saved: Saved } = $props();
	const LIMIT = 5;
	let texts = $state<Record<string, string>>({});

	const change = (project: Project, values: Record<string, string>, done: string) => saved.change('projects', [{ ...project.record!, values }], done);
	function step(event: SubmitEvent, project: Project) {
		event.preventDefault();
		const next = texts[project.href]?.trim();
		if (next) void change(project, { next }, `Next step: “${next}”.`);
	}
</script>

{#snippet list(rows: Project[])}
	<ul class="rows" role="list">
		{#each rows as project (project.href)}
			<li>
				<a class="name" href={project.href}>{project.name}</a>
				{#if project.record}
					<form onsubmit={(event) => step(event, project)}>
						<input class="input" aria-label="Next step for {project.name}" placeholder="Next step" maxlength="500" autocomplete="off" enterkeyhint="done" bind:value={texts[project.href]} />
						{#if texts[project.href]?.trim()}<button class="button" disabled={saved.busy}>Save</button>
						{:else}<button type="button" class="button" aria-label="Put {project.name} under Later" disabled={saved.busy} onclick={() => change(project, { status: 'later' }, `Later: “${project.name}”.`)}>Later</button>{/if}
					</form>
				{:else}
					<p class="facts"><span>No next step in its note. Its page can set one.</span></p>
				{/if}
			</li>
		{/each}
	</ul>
{/snippet}

{@render list(projects.slice(0, LIMIT))}
{#if projects.length > LIMIT}
	<details>
		<summary>{projects.length - LIMIT} more</summary>
		{@render list(projects.slice(LIMIT))}
	</details>
{/if}

<style>
	form {
		display: flex;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
	form .button {
		flex: none;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
</style>
