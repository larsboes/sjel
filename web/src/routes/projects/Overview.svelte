<script lang="ts">
	import type { Workshop } from '#lib/server/projects/workshop.js';

	/** The numbers of a project, a repository or a client. Each one leads to its section. */
	let { tasks, overdue, workshop, at = 'repositories' }: { tasks: number; overdue: number; workshop: Workshop | null; /** The section with the updates. */ at?: string } = $props();
	const updates = $derived(workshop?.repositories.reduce((sum, one) => sum + one.updates, 0) ?? 0);
</script>

{#snippet figure(label: string, value: number, to: string, note = '')}
	<div>
		<dt>{label}</dt>
		<dd>{#if value}<a href="#{to}" aria-label="{value} {label}">{value}</a>{:else}0{/if}</dd>
		{#if note}<dd class="note warn">{note}</dd>{/if}
	</div>
{/snippet}

<dl class="figures">
	{@render figure('Open tasks', tasks, 'tasks', overdue ? `${overdue} overdue` : '')}
	{#if workshop}
		{#if workshop.found === null}<div><dt>Open findings</dt><dd>Unknown</dd></div>{:else}{@render figure('Open findings', workshop.found, 'findings', workshop.urgent ? `${workshop.urgent} urgent` : '')}{/if}
		{#if updates}{@render figure('Updates', updates, at)}{/if}
	{/if}
</dl>

<style>
	div {
		position: relative;
	}
	a {
		color: inherit;
		text-decoration: none;
	}
	/* The whole field is the link. */
	a::after {
		content: '';
		position: absolute;
		inset: 0;
	}
	a:hover {
		text-decoration: underline;
		text-decoration-thickness: 1px;
	}
	a:focus-visible {
		outline: none;
	}
	a:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: -3px;
		border-radius: var(--radius-small);
	}
	.warn {
		color: var(--warn);
		font-weight: 550;
	}
</style>
