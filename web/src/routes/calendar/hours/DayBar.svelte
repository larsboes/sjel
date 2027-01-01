<script lang="ts">
	import { clock, DAY_MINUTES, painted, type DayHours, type Part, type Range } from '#lib/hours.js';

	type Props = {
		day: DayHours;
		/** The events of a real day, so that the hours fit around them. */
		events: Range[];
		/** Null removes. */
		brush: Part | null;
		/** The first hour of the bar. It ends at midnight. */
		first: number;
		disabled: boolean;
		paint: (day: DayHours) => void;
		open: () => void;
	};
	let { day, events, brush, first, disabled, paint, open }: Props = $props();

	const STEP = 30;
	/** A finger that moves less than this taps. */
	const SLOP = 6;
	let bar: HTMLElement;
	let start: { x: number; minute: number } | null = null;
	let stroke = $state<Range | null>(null);

	const shown = $derived(stroke ? painted(day, stroke, brush) : day);
	const span = $derived(DAY_MINUTES - first * 60);
	const share = (minute: number) => `${(Math.max(0, minute - first * 60) / span) * 100}%`;
	const box = ([from, until]: Range) => ({ x: share(from), width: share(until - Math.max(from, first * 60) + first * 60) });

	function minuteAt(x: number): number {
		const { left, width } = bar.getBoundingClientRect();
		return first * 60 + Math.min(1, Math.max(0, (x - left) / width)) * span;
	}
	function down(event: PointerEvent) {
		if (disabled || !event.isPrimary || event.button !== 0) return;
		start = { x: event.clientX, minute: minuteAt(event.clientX) };
		bar.setPointerCapture(event.pointerId);
	}
	function move(event: PointerEvent) {
		if (!start || (!stroke && Math.abs(event.clientX - start.x) < SLOP)) return;
		const now = minuteAt(event.clientX);
		const from = Math.floor(Math.min(start.minute, now) / STEP) * STEP;
		stroke = [from, Math.min(DAY_MINUTES, Math.max(from + STEP, Math.ceil(Math.max(start.minute, now) / STEP) * STEP))];
	}
	function up() {
		if (!start) return;
		if (stroke) paint(painted(day, stroke, brush));
		else open();
		cancel();
	}
	function cancel() {
		start = null;
		stroke = null;
	}
</script>

<svelte:window onkeydown={(e) => e.key === 'Escape' && cancel()} />

<!-- The times of an opened day do the same with a keyboard, so this is only for a pointer. -->
<div class="bar" bind:this={bar} aria-hidden="true" data-testid="bar" onpointerdown={down} onpointermove={move} onpointerup={up} onpointercancel={cancel}>
	<!-- SVG attributes, because the content security policy blocks inline styles in the HTML of the server. -->
	<svg>
		{#each { length: Math.floor((24 - first) / 3) - 1 } as _, i (i)}<line x1={share((first + (i + 1) * 3) * 60)} x2={share((first + (i + 1) * 3) * 60)} y2="100%" />{/each}
		{#each shown.free as range (range[0])}<rect class="free" {...box(range)} />{/each}
		{#each shown.work as range (range[0])}<rect class="work" {...box(range)} />{/each}
		{#each events as range, i (i)}<rect class="event" {...box(range)} />{/each}
	</svg>
	{#if stroke}<output style:left={share((stroke[0] + stroke[1]) / 2)}>{clock(stroke[0])} – {clock(stroke[1])}</output>{/if}
</div>

<style>
	.bar {
		position: relative;
		height: 2.75rem;
		border-radius: var(--radius-small);
		background: var(--fill);
		cursor: crosshair;
		/* The page still scrolls up and down under a finger. */
		touch-action: pan-y;
		user-select: none;
		-webkit-user-select: none;
	}
	.bar > * {
		position: absolute;
		pointer-events: none;
	}
	svg {
		inset: 0;
		width: 100%;
		height: 100%;
		overflow: visible;
	}
	line {
		stroke: var(--line);
	}
	rect {
		y: 0.25rem;
		height: 2.25rem;
		rx: 0.5rem;
	}
	.work {
		fill: var(--accent);
	}
	.free {
		fill: var(--accent-soft);
		stroke: var(--accent);
		stroke-width: 1.5px;
	}
	/* Events are a line at the lower edge. */
	.event {
		y: 2rem;
		height: 0.3125rem;
		rx: 0.15rem;
		fill: var(--warn);
		stroke: var(--surface);
	}
	output {
		z-index: 2;
		bottom: calc(100% + 0.375rem);
		translate: -50%;
		padding: 0.25rem 0.625rem;
		border-radius: 1rem;
		background: var(--text);
		color: var(--surface);
		font-size: 0.875rem;
		font-variant-numeric: tabular-nums;
		font-weight: 600;
		white-space: nowrap;
	}
	@media (forced-colors: active) {
		.work {
			fill: Highlight;
		}
		.event {
			fill: CanvasText;
		}
	}
</style>
