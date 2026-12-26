<script lang="ts">
	import { onMount } from 'svelte';
	import { COPY_PATH, decodeCopy, type OfflineCopy } from '#lib/trips/offline.js';
	import { formatDuration, localTime, shortDay } from '#lib/trips/time.js';
	import TripPage from '#lib/trips/ui/TripPage.svelte';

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
	const age = $derived.by(() => {
		if (!copy) return '';
		const minutes = Math.floor((now - copy.saved_at) / 60_000);
		return minutes < 1 ? 'less than a minute ago' : minutes < 48 * 60 ? `${formatDuration(minutes * 60_000)} ago` : `${Math.floor(minutes / 1440)} days ago`;
	});
	const here = Intl.DateTimeFormat().resolvedOptions().timeZone;
	const saved = $derived(copy ? localTime(copy.saved_at, here) : null);
	const savedDay = $derived(saved && saved.date !== localTime(now, here).date ? shortDay(saved.date) : '');
</script>

<svelte:head><title>Offline copy · Sjel</title></svelte:head>

{#if copy?.trip}
	<div class="notice">
		<p><strong>Offline copy</strong>, read-only<br />Saved {savedDay ? `${savedDay}, ` : ''}{saved!.time} ({age})</p>
		<a href="/trips/{encodeURIComponent(copy.trip.id)}" data-sveltekit-reload>Try live<span class="visually-hidden"> version of the trip</span></a>
	</div>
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

<style>
	.notice {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		margin-bottom: -1rem;
		padding-block: 0.375rem;
		font-size: 0.875rem;
		line-height: 1.35;
	}
	.notice a {
		display: grid;
		flex: none;
		align-items: center;
		min-height: var(--target);
		color: inherit;
		font-weight: 600;
	}
</style>
