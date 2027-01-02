<script lang="ts">
	/** The mark of a state beside its words. It moves for a moment when something starts to run, and then stays still. */
	let { tone }: { tone: '' | 'runs' | 'failed' } = $props();
</script>

{#if tone}<span class={tone} aria-hidden="true"></span>{/if}

<style>
	span {
		display: inline-block;
		flex: none;
		width: 0.5rem;
		height: 0.5rem;
		margin-right: 0.4375rem;
		border-radius: 50%;
		background: var(--accent);
		vertical-align: 0.0625rem;
	}
	.failed {
		background: var(--danger);
	}
	@media (prefers-reduced-motion: no-preference) {
		/* Less than five seconds, so that no page needs a button to stop it. */
		.runs {
			animation: pulse 2.4s ease-in-out 2;
		}
	}
	@keyframes pulse {
		50% {
			opacity: 0.35;
			scale: 0.75;
		}
	}
	@media (forced-colors: active) {
		span {
			background: CanvasText;
		}
	}
</style>
