<script lang="ts">
	import type { Fix } from '#lib/server/overview/views.js';
	import Severity from './Severity.svelte';

	type Item = {
		id: string;
		target: string;
		title: string;
		why: string;
		command: string;
		urgent: boolean;
	};
	type Props = {
		items: Item[];
		fixes: Fix[];
	};
	let { items, fixes }: Props = $props();
</script>

<ol class="rows" role="list">
	{#each items as item (item.id)}
		<li>
			<div class="row">
				<h3>{item.title}</h3>
				<div class="facts">
					{#if item.urgent}<span class="tag danger">Urgent</span>{/if}
					{#if !item.title.includes(item.target)}<span>{item.target}</span>{/if}
				</div>
			</div>
			<p class="muted">{item.why}</p>
			{#if item.command}<p><code>{item.command}</code></p>{/if}
		</li>
	{/each}
	{#each fixes as fix (`${fix.package}@${fix.latest}`)}
		<li>
			<div class="row">
				<h3>Update {fix.package} from {fix.current} to {fix.latest}</h3>
				<div class="facts"><Severity of={fix.severity} /></div>
			</div>
			<p class="muted">{fix.reason}</p>
			<p class="small">
				{#each fix.projects as name, i (name)}{i ? ', ' : ''}<a href="/projects/{name}">{name}</a
					>{/each}
			</p>
		</li>
	{/each}
</ol>

<style>
	li {
		display: grid;
		gap: 0.25rem;
	}
	p {
		max-width: 44rem;
	}
</style>
