<script lang="ts">
	let { of, proposed = false }: { of: string; proposed?: boolean } = $props();
</script>

{#if of}
	<span class={['tag', { strong: of === 'adopt' && !proposed }]}
		>{of[0]!.toUpperCase()}{of.slice(1)}{proposed ? ', to confirm' : ''}</span
	>
{/if}
