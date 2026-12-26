<script lang="ts">
	import RecordList from '#lib/records/RecordList.svelte';

	let { data } = $props();
</script>

<RecordList {data} />
