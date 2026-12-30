<script lang="ts">
	import type { Links } from './edits.svelte.js';

	/** What was saved last, with the way back, or why something was not saved. The page says where it floats. */
	let { links }: { links: Links } = $props();
	const { notice } = $derived(links);
</script>

<div class="room" role="status">
	{#if links.error}
		<div class="said glass"><p>{links.error}</p><button class="button quiet" onclick={() => (links.error = '')}>Close</button></div>
	{:else if notice}
		<div class="said glass">
			<p><strong>{notice.title}</strong>{#if notice.text}<small>{notice.text}</small>{/if}</p>
			{#if notice.back}<button class="button quiet" disabled={links.busy} onclick={notice.back}>Undo</button>{/if}
			<button class="button icon" aria-label="Close the message" onclick={() => (links.notice = undefined)}><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg></button>
		</div>
	{/if}
</div>

<style>
	.room {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		justify-items: center;
		pointer-events: none;
	}
	.said {
		display: flex;
		align-items: center;
		gap: 0.25rem;
		max-width: min(100%, 28rem);
		padding: 0.375rem 0.375rem 0.375rem 1.125rem;
		border-radius: 1.75rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		pointer-events: auto;
		animation: come 200ms cubic-bezier(0.2, 0.8, 0.2, 1);
	}
	p {
		flex: 1;
		min-width: 0;
		line-height: 1.3;
	}
	p :is(strong, small) {
		display: block;
	}
	strong {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-weight: 600;
	}
	small {
		color: var(--muted);
		font-size: 0.8125rem;
	}
	@keyframes come {
		from {
			opacity: 0;
			translate: 0 0.5rem;
		}
	}
	@media (prefers-reduced-motion: reduce) {
		.said {
			animation: none;
		}
	}
</style>
