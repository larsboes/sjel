<script lang="ts">
	import MapPage from '#lib/trips/ui/MapPage.svelte';

	let { data } = $props();
</script>

<MapPage trip={data.trip} settings={data.settings} known={data.points} />
