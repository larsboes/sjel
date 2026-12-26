<script lang="ts">
	import { send } from '#lib/queue/actions.js';
	import { Feed } from '#lib/queue/feed.svelte.js';
	import QueueView from './QueueView.svelte';

	const feed = new Feed();
	let visibility = $state<DocumentVisibilityState>();
	$effect(() => {
		if (visibility === 'visible') return feed.start();
	});
</script>

<svelte:head><title>Queue · Sjel</title></svelte:head>
<svelte:document bind:visibilityState={visibility} />

<QueueView queue={feed.queue} now={feed.now} lastContact={feed.lastContact} {send} refresh={() => feed.refresh()} />
