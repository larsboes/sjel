<script lang="ts">
	import { onMount } from 'svelte';
	import { COPY_PATH, decodeCopy, type OfflineCopy } from '#lib/trips/offline.js';
	import TripPage from '#lib/trips/ui/TripPage.svelte';
	import CopyNotice from '#lib/ui/CopyNotice.svelte';

	/** Undefined while it is read. Null when this device has none. */
	let copy = $state.raw<OfflineCopy | null>();
	let now = $state(0);

	onMount(() => {
		now = Date.now();
		const timer = setInterval(() => (now = Date.now()), 30_000);
		void (async () => {
			// Only what is stored counts here, never a fresh answer.
			const found = 'caches' in window ? await caches.match(COPY_PATH) : undefined;
			copy = found ? decodeCopy(await found.json()) : null;
		})().catch(() => (copy = null));
		return () => clearInterval(timer);
	});
</script>

<svelte:head><title>Offline copy · Sjel</title></svelte:head>

{#if copy?.trip}
	<CopyNotice savedAt={copy.saved_at} {now} href="/trips/{encodeURIComponent(copy.trip.id)}" of="the trip" />
	<TripPage view={copy.trip} {now} offline />
{:else if copy === undefined}
	<h1>Offline copy</h1>
	<p class="muted">Reading the copy on this device…</p>
	<noscript><p>The offline copy needs JavaScript.</p></noscript>
{:else}
	<h1>No connection</h1>
	<p>{copy ? 'There was no current or coming trip when this device last reached Sjel.' : 'This device has no offline copy. It gets one when you open Sjel with a connection.'}</p>
	<p><a class="button" href="/" data-sveltekit-reload>Try again</a></p>
{/if}
