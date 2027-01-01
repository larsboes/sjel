<script lang="ts">
	import Compare from './Compare.svelte';
	import Planner from './Planner.svelte';

	let { data } = $props();
</script>

<!-- Another layout is another set of furniture and another list of steps to undo. -->
{#if data.beside}<Compare {data} beside={data.beside} />
{:else}{#key `${data.flat}/${data.stamp}/${data.layout?.id}`}<Planner {data} />{/key}{/if}
