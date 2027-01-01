<script lang="ts" module>
	export type Scale = { x: (at: number) => number; y: (value: number) => number; left: number; right: number; top: number; bottom: number };
</script>

<script lang="ts">
	import type { Snippet } from 'svelte';
	import { dateAxis, nearest, valueAxis } from './axis.js';

	/**
	 * The frame of each chart here: whole values on the right, dates below, and one position that a finger, the mouse
	 * and the arrow keys move. The page shows the value of that position beside the chart.
	 */
	let { at, low, high, index = $bindable(), value, id, label, says, tall = false, children }: {
		/** The times of the readings, in order. */
		at: number[];
		/** The smallest and the largest value of every line, in euros. */
		low: number;
		high: number;
		index: number;
		/** The value at the position, for the dot. */
		value: number | null;
		id?: string;
		label: string;
		/** The position in words, for a screen reader. */
		says: string;
		tall?: boolean;
		children: Snippet<[Scale]>;
	} = $props();

	const GUTTER = 56;
	const DATES = 24;
	const EDGE = 6;
	let width = $state(340);
	let slider = $state<HTMLInputElement>();
	/** The chosen position, while the mouse only looks at others. */
	let chosen: number | null = null;

	const height = $derived((width < 560 ? 150 : 210) + (tall ? 50 : 0));
	const axis = $derived(valueAxis(low, high));
	const from = $derived(at[0]!);
	const to = $derived(at.at(-1)!);
	const scale = $derived<Scale>({
		x: (time) => (to === from ? (width - GUTTER) / 2 : EDGE + ((time - from) / (to - from)) * (width - GUTTER - 2 * EDGE)),
		y: (v) => 8 + (1 - (v - axis.from) / (axis.to - axis.from)) * (height - 8),
		left: 0,
		right: width - GUTTER,
		top: 8,
		bottom: height
	});
	const dates = $derived(dateAxis(from, to));
	const x = $derived(scale.x(at[index] ?? to));

	type Touch = PointerEvent & { currentTarget: HTMLElement };
	function look(event: Touch) {
		const left = event.currentTarget.getBoundingClientRect().left;
		const share = (event.clientX - left - EDGE) / (width - GUTTER - 2 * EDGE);
		index = nearest(at, from + share * (to - from));
	}
	function press(event: Touch) {
		chosen = index;
		// A finger may be about to scroll the page. So it counts when it moves across or lifts.
		if (event.pointerType !== 'mouse') return;
		look(event);
		chosen = index;
	}
	function move(event: Touch) {
		chosen ??= index;
		look(event);
		if (event.pointerType === 'mouse' && event.buttons) chosen = index;
	}
	function lift(event: Touch) {
		look(event);
		chosen = index;
	}
	/** The mouse left, or the finger scrolls the page. */
	function leave() {
		if (chosen !== null && chosen < at.length) index = chosen;
		chosen = null;
	}

	/** Brings the chart into view and gives it the keys. */
	export function focus() {
		// Safari does not scroll to a slider that gets the focus.
		slider?.focus({ preventScroll: true });
		slider?.parentElement?.scrollIntoView({ block: 'center' });
	}
</script>

<div class="plot" role="presentation" bind:clientWidth={width} onpointerdown={press} onpointermove={move} onpointerup={lift} onpointerleave={leave} onpointercancel={leave}>
	<svg viewBox="0 0 {width} {height + DATES}" aria-hidden="true">
		{#each axis.ticks as tick (tick.value)}
			<line class="grid" x1="0" x2={scale.right} y1={scale.y(tick.value)} y2={scale.y(tick.value)} />
			<text x={width} y={scale.y(tick.value) + 4} text-anchor="end">{tick.label}</text>
		{/each}
		{#each dates as date (date.at)}
			{const near = $derived(scale.x(date.at))}
			<text x={near} y={height + 18} text-anchor={near < 20 ? 'start' : near > scale.right - 20 ? 'end' : 'middle'}>{date.label}</text>
		{/each}
		{@render children(scale)}
		<line class="cursor" x1={x} x2={x} y1={scale.top} y2={scale.bottom} />
		{#if value !== null}<circle cx={x} cy={scale.y(value)} r="5" />{/if}
	</svg>
	<input bind:this={slider} {id} type="range" min="0" max={at.length - 1} step="1" bind:value={index} aria-label={label} aria-valuetext={says} />
</div>

<style>
	.plot {
		position: relative;
		min-width: 0;
		/* The width of the drawing must not hold the panel open when the window gets narrower. */
		overflow: hidden;
		border-radius: 0.25rem;
		cursor: crosshair;
		/* A finger across the chart moves the position. Up and down still scrolls the page. */
		touch-action: pan-y;
		user-select: none;
		-webkit-user-select: none;
	}
	.plot:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	svg {
		display: block;
		width: 100%;
	}
	text {
		fill: var(--muted);
		font-size: 12px;
		font-variant-numeric: tabular-nums;
	}
	.grid {
		stroke: var(--line);
	}
	.cursor {
		stroke: var(--muted);
		opacity: 0.5;
	}
	circle {
		fill: var(--accent);
		stroke: var(--surface);
		stroke-width: 2;
	}
	/* The keys and a screen reader use the slider. A finger uses the chart itself. */
	input {
		position: absolute;
		inset: auto 0 0;
		width: 100%;
		margin: 0;
		opacity: 0;
		pointer-events: none;
	}
</style>
