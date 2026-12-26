<script lang="ts">
	import { Feed } from '#lib/queue/feed.svelte.js';
	import StateIcon from '#lib/queue/StateIcon.svelte';
	import { counts, group, noLiveData } from '#lib/queue/view.js';

	const feed = new Feed();
	let visibility = $state<DocumentVisibilityState>();
	$effect(() => {
		if (visibility === 'visible') return feed.start();
	});
	const groups = $derived(feed.queue && group(feed.queue.jobs, feed.now));
	const text = $derived.by(() => {
		if (groups === undefined) return 'Checking…';
		return groups ? counts(groups) : noLiveData(feed.now, feed.lastContact).replace(/^n/, 'N');
	});
	const failed = $derived(!!groups?.failed.length);
</script>

<svelte:document bind:visibilityState={visibility} />

<p class={['panel number', { failed }]}>
	{#if failed}<StateIcon state="failed" />{/if}
	<a class="name" href="/queue">Queue</a> <span class="text">{text}</span>
</p>

<style>
	p {
		position: relative;
		display: flex;
		align-items: center;
		flex-wrap: wrap;
		gap: 0 0.75rem;
	}
	a {
		line-height: 2.75rem;
	}
	/* The whole line opens the queue. */
	a::after {
		content: '';
		position: absolute;
		inset: 0;
		border-radius: var(--radius);
	}
	a:focus-visible {
		outline: none;
	}
	a:focus-visible::after {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	.text {
		color: var(--muted);
	}
	.panel {
		padding-block: 0.25rem;
	}
	.failed {
		background: var(--danger-soft);
	}
	.failed,
	.failed :is(a, .text) {
		color: var(--danger);
	}
	.failed .text {
		font-weight: 550;
	}
</style>
