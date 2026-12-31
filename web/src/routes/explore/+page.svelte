<script lang="ts">
	import Workspace from './Workspace.svelte';
	let { data } = $props();
</script>
<svelte:head><title>Explore · Sjel</title></svelte:head>
{#key JSON.stringify([data.scope, data.by, data.at, data.version, data.view, data.flat])}
	<Workspace {data}/>
{/key}
