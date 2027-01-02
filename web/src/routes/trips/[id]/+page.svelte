<script lang="ts">
	import TripPage from '#lib/trips/ui/TripPage.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';

	let { data } = $props();
</script>

{#key data.view.id}
	<TripPage view={data.view} prep={data.prep} stored={data.stored} original={data.original} now={data.now} map={data.map} />
	<OntologyTrail context={data.ontology} />
{/key}
