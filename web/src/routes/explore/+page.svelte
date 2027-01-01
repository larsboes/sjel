<script lang="ts">
	import Workspace from './Workspace.svelte';
	let { data } = $props();
</script>
<svelte:head><title>Explore · Sjel</title></svelte:head>
{#key `${data.scope}\0${data.by}\0${data.at}\0${data.version}\0${data.view}\0${data.flat}`}
	<Workspace {data}/>
{/key}
