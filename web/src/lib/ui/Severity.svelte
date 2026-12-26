<script lang="ts">
	let { of }: { of: string } = $props();
	const strong = $derived(of === 'critical' || of === 'high');
</script>

{#if of && of !== 'unknown'}
	<span class={['tag', { danger: strong }]}>{of[0]!.toUpperCase()}{of.slice(1)} severity</span>
{:else}
	<span>Severity unknown</span>
{/if}
