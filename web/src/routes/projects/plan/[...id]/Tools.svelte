<script lang="ts">
	import type { Workshop } from '#lib/server/projects/workshop.js';
	import { counted, someOf } from '#lib/ui/text.js';
	import Verdict from '#lib/ui/Verdict.svelte';

	/** What the repositories of the project use. An area opens in place. */
	let { of }: { of: Workshop['tools'] } = $props();
	const uid = $props.id();
</script>

<section class="block">
	<h2>Tools <span class="count">{of.reduce((sum, { tools }) => sum + tools.length, 0)}</span></h2>
	<div class="panel">
		{#each of as { title, tools } (title)}
			{const findings = $derived(tools.reduce((sum, tool) => sum + tool.findings, 0))}
			<details name="{uid}-tools">
				<summary>
					<span class="title">{title || 'Other'}</span>
					{#if findings}<span class="small issue">{counted(findings, 'finding')}</span>{/if}
					<span class="number muted">{tools.length}</span>
				</summary>
				<ul class="rows" role="list">
					{#each tools as tool (tool.href)}
						<li class="row opens">
							<div>
								<a class="name" href={tool.href}>{tool.name}</a>
								{#if tool.versions.length}<p class="muted small">{someOf(tool.versions)}</p>{/if}
							</div>
							<span class="facts">
								{#if tool.findings}<span class={['issue', { urgent: tool.urgent }]}>{counted(tool.findings, 'finding')}</span>{/if}
								<Verdict of={tool.verdict} />
							</span>
						</li>
					{/each}
				</ul>
			</details>
		{/each}
	</div>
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
		font-weight: 550;
	}
	details + details {
		border-top: 1px solid var(--line);
	}
	.row {
		overflow-wrap: anywhere;
	}
	.issue {
		color: var(--warn);
		font-weight: 550;
	}
	.issue.urgent {
		color: var(--danger);
	}
</style>
