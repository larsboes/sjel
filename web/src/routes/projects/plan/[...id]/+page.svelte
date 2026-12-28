<script lang="ts">
	import NoteText from '#lib/note/NoteText.svelte';
	import DataAge from '#lib/ui/DataAge.svelte';
	import PlanRow from '../../PlanRow.svelte';

	let { data } = $props();
	const plan = $derived(data.plan);
</script>

<svelte:head><title>{plan.name} · Projects · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/projects">Projects</a></p>
	<h1>{plan.name}</h1>
	{#if plan.summary}<p>{plan.summary}</p>{/if}
	{#if plan.status !== 'active'}<p><span class="tag">{plan.status}</span></p>{/if}
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#if plan.next.length}
	<section class="block">
		<h2>Next step</h2>
		<div class="panel"><NoteText of={[{ type: 'text', spans: plan.next }]} /></div>
	</section>
{/if}

{#if plan.tasks.length}
	<section class="block">
		<h2>Tasks <span class="count">{plan.tasks.length}</span></h2>
		<ul class="rows" role="list">
			{#each plan.tasks as task (task.href)}
				<li class="row opens">
					<a class="name" href={task.href}>{task.title}</a>
					<span class="facts">
						{#if task.doing}<span>In progress</span>{/if}
						{#if task.due}<span class={{ overdue: task.overdue }}>{task.overdue ? `Overdue ${task.due}` : task.due}</span>{/if}
					</span>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if plan.inside.length}
	<section class="block">
		<h2>Projects inside <span class="count">{plan.inside.length}</span></h2>
		<ul class="rows" role="list">{#each plan.inside as row (row.href)}<PlanRow of={row} />{/each}</ul>
	</section>
{/if}

{#if plan.blocks.length}
	<section class="block" aria-label="Plan">
		<div class="panel"><NoteText of={plan.blocks} sections /></div>
	</section>
{/if}
{#if plan.obsidian}<p class="small"><a href={plan.obsidian}>Edit in Obsidian</a></p>{/if}

<style>
	.overdue {
		color: var(--warn);
		font-weight: 550;
	}
</style>
