<script lang="ts">
	import TripPage from '#lib/trips/ui/TripPage.svelte';

	let { data } = $props();
</script>

{#key data.view.id}
	<TripPage view={data.view} original={data.original} now={data.now} map={data.map} />
{/key}
