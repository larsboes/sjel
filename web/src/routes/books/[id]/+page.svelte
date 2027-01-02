<script lang="ts">
	import RecordPage from '#lib/records/RecordPage.svelte';

	let { data } = $props();
</script>

<RecordPage {data} />
