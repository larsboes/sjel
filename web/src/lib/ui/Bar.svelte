<script lang="ts">
	/** Shares of one bar in percent, from the left. SVG attributes, because the content security policy blocks inline styles. */
	type Tone = 'accent' | 'mid' | 'soft' | 'plain' | 'warn';
	let { parts, tall = false }: { parts: { share: number; tone?: Tone }[]; tall?: boolean } = $props();

	const placed = $derived(
		parts.map((part, i) => ({ ...part, x: parts.slice(0, i).reduce((sum, p) => sum + p.share, 0) }))
	);
</script>

<svg class={{ tall }} viewBox="0 0 100 1" preserveAspectRatio="none" aria-hidden="true">
	{#each placed as part, i (i)}
		<rect class={part.tone ?? 'accent'} x={part.x} width={Math.max(0, part.share)} height="1" />
	{/each}
</svg>

<style>
	svg {
		display: block;
		width: 100%;
		height: 0.4375rem;
		border-radius: 999px;
		background: var(--fill);
		overflow: hidden;
	}
	.tall {
		height: 0.875rem;
		border-radius: 0.375rem;
	}
	.accent {
		fill: var(--accent);
	}
	.mid {
		fill: color-mix(in oklab, var(--accent) 55%, transparent);
	}
	.soft {
		fill: color-mix(in oklab, var(--accent) 28%, transparent);
	}
	.plain {
		fill: var(--fill-strong);
	}
	.warn {
		fill: var(--warn);
	}
</style>
