<script lang="ts">
	import Severity from './Severity.svelte';

	type Update = {
		package: string;
		current: string;
		latest: string;
		severity: string;
		vuln: string;
		route: string;
		reason: string;
	};
	let { of }: { of: Update[] } = $props();
</script>

<ul role="list">
	{#each of as update, i (i)}
		<li>
			<div class="row">
				<span
					>{update.package}
					<span class="number">{update.current} <span aria-label="to">→</span> {update.latest}</span
					></span
				>
				<span class="facts"><span>{update.route}</span><Severity of={update.severity} /></span>
			</div>
			{#if update.reason || update.vuln}
				<p class="muted small">{[update.vuln, update.reason].filter(Boolean).join(' · ')}</p>
			{/if}
		</li>
	{/each}
</ul>

<style>
	ul {
		display: grid;
		gap: 0.625rem;
		padding-left: 0.75rem;
		border-left: 2px solid var(--line);
	}
</style>
