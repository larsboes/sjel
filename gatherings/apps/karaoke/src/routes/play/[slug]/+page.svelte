<script lang="ts">
	import Player from '#lib/Player.svelte';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
</script>

<Player deck={data.deck} slides={data.slides} minutes={data.minutes} />
