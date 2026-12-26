<script lang="ts">
	import Planner from './Planner.svelte';

	let { data } = $props();
</script>

<!-- Another layout is another set of furniture and another list of steps to undo. -->
{#key `${data.flat}/${data.stamp}/${data.layout?.id}`}<Planner {data} />{/key}
