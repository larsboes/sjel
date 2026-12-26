<script lang="ts">
	import { page } from '$app/state';

	const missing = $derived(page.status === 404);
</script>

<svelte:head><title>{missing ? 'Not found' : 'Error'} · Sjel</title></svelte:head>

<h1>{missing ? 'This page does not exist' : 'This page did not load'}</h1>
<p class="muted">
	{missing ? page.error?.message : 'The app had an error. Its log on the node has the details.'}
</p>
<p><a href="/">Go to Home</a></p>
