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
		mapHref?: string;
		packageHref?: string;
		technology?: string;
	};
	let { of }: { of: Update[] } = $props();
</script>

<ul role="list">
	{#each of as update, i (i)}
		<li>
			<div class="row">
				<span
					>{#if update.packageHref}<a href={update.packageHref}>{update.package}</a>{:else}{update.package}{/if}
					<span class="number">{update.current} <span aria-label="to">→</span> {update.latest}</span
					></span
				>
				<span class="facts">
					{#if update.mapHref}<a class="small" href={update.mapHref}>Map</a>{/if}
					{#if update.technology}<a class="small" href="/tools/technology/{encodeURIComponent(update.technology)}">{update.technology}</a>{/if}
					<span>{update.route}</span><Severity of={update.severity} />
				</span>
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
