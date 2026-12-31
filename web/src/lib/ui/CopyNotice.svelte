<script lang="ts">
	import { formatDuration, localTime, shortDay } from '#lib/trips/time.js';

	/** Says that a page shows the copy on this device, and how old that is. */
	let { savedAt, now, href, of }: { savedAt: number; now: number; href: string; /** What the link opens, for a screen reader. */ of: string } = $props();
	const age = $derived.by(() => {
		const minutes = Math.floor((now - savedAt) / 60_000);
		return minutes < 1 ? 'less than a minute ago' : minutes < 48 * 60 ? `${formatDuration(minutes * 60_000)} ago` : `${Math.floor(minutes / 1440)} days ago`;
	});
	const here = Intl.DateTimeFormat().resolvedOptions().timeZone;
	const saved = $derived(localTime(savedAt, here));
	const day = $derived(saved.date === localTime(now, here).date ? '' : `${shortDay(saved.date)}, `);
</script>

<div>
	<p><strong>Offline copy</strong>, read-only<br />Saved {day}{saved.time} ({age})</p>
	<a {href} data-sveltekit-reload>Try live<span class="visually-hidden"> version of {of}</span></a>
</div>

<style>
	div {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		margin-bottom: -1rem;
		padding: 0.375rem 0.875rem;
		border-radius: var(--radius);
		background: var(--warn-soft);
		color: var(--warn);
		font-size: 0.875rem;
		line-height: 1.35;
	}
	a {
		display: grid;
		flex: none;
		align-items: center;
		min-height: var(--target);
		color: inherit;
		font-weight: 600;
	}
</style>
