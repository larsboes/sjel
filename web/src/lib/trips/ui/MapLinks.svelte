<script lang="ts">
	import { appleMaps, googleMaps, type Target } from '../maps.js';

	let { to }: { to: Target } = $props();
</script>

<p>
	<a class="button" href={appleMaps(to)} rel="noreferrer">Apple Maps<span class="visually-hidden">: {to.name}</span></a>
	<a class="button" href={googleMaps(to)} rel="noreferrer">Google Maps<span class="visually-hidden">: {to.name}</span></a>
</p>

<style>
	p {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.button {
		flex: 1 1 auto;
	}
</style>
