<script lang="ts">
	import Workspace from './Workspace.svelte';
	let { data } = $props();
</script>
<svelte:head><title>{data.tools ? 'Technology graph' : 'Explore'} · Sjel</title></svelte:head>
{#key JSON.stringify([data.tools, data.at, data.version, data.view])}
	<Workspace {data}/>
{/key}
