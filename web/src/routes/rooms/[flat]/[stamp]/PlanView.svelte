<script lang="ts">
	import { corners, gaps, mainAngle, normal, rotate, type Piece, type Plan, type Point } from '../../plan.js';

	type Props = {
		plan: Plan;
		pieces: Piece[];
		comparison: Piece | null;
		/** Where the selected piece could stand. The numbers are those of the list beside the plan. */
		places: Piece[];
		selected: string;
		wrong: Set<string>;
		onselect: (id: string) => void;
		/** A drag to a new place. The planner pulls it to a wall that is close. */
		ondrag: (id: string, to: Point) => void;
		/** The end of a drag, which becomes one step of Undo. */
		ondrop: () => void;
		onnudge: (id: string, by: Point) => void;
		onturn: (id: string, by: number) => void;
	};
	let { plan, pieces, comparison, places, selected, wrong, onselect, ondrag, ondrop, onnudge, onturn }: Props = $props();

	/** Turns the plan so that its longest wall is straight. All positions stay in metres of the scan. */
	const angle = $derived(-mainAngle(plan.walls));
	const upright = (p: Point) => rotate(p, angle);
	const frame = $derived.by(() => {
		const points = [
			...plan.walls.flatMap((s) => [{ x: s.x1, y: s.y1 }, { x: s.x2, y: s.y2 }]),
			...plan.pieces.flatMap((p) => corners(p))
		].map(upright);
		const [xs, ys] = [points.map((p) => p.x), points.map((p) => p.y)];
		const [x, y] = [Math.min(...xs) - 0.4, Math.min(...ys) - 0.4];
		return { x, y, w: Math.max(...xs) + 0.4 - x, h: Math.max(...ys) + 0.4 - y };
	});

	let width = $state(0);
	let height = $state(0);
	let zoom = $state(1);
	let shift = $state<Point>({ x: 0, y: 0 });
	/** The buttons have a strip of their own above and below the plan. */
	const STRIP = 52;
	const usable = $derived(height - 2 * STRIP);
	/** Pixels for one metre. */
	const scale = $derived(width && usable > 0 ? Math.min(width / frame.w, usable / frame.h) * zoom : 0);
	const origin = $derived({
		x: width / 2 - (frame.x + frame.w / 2) * scale + shift.x,
		y: STRIP + usable / 2 - (frame.y + frame.h / 2) * scale + shift.y
	});
	const shown = $derived(pieces.filter((p) => !p.away));
	const current = $derived(shown.find((p) => p.id === selected));
	const distances = $derived(current ? gaps(current, plan.walls, shown).filter((g) => g.metres > 0.02) : []);
	const screen = (p: Point): Point => {
		const u = upright(p);
		return { x: origin.x + u.x * scale, y: origin.y + u.y * scale };
	};
	const path = (points: Point[]) => `M${points.map((p) => `${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join('L')}Z`;

	function setZoom(next: number) {
		const to = Math.min(6, Math.max(1, next));
		// The selected piece stays in the middle, so a zoom shows what is being placed.
		const centre = current ? upright(current) : { x: frame.x + frame.w / 2, y: frame.y + frame.h / 2 };
		const at = (scale / zoom) * to;
		shift =
			to === 1
				? { x: 0, y: 0 }
				: { x: (frame.x + frame.w / 2 - centre.x) * at, y: (frame.y + frame.h / 2 - centre.y) * at };
		zoom = to;
	}

	let svg = $state<SVGSVGElement>();
	let drag: { id: string; grip: Point; start: Point; moved: boolean } | null = null;
	const pointer = (event: PointerEvent): Point => {
		const box = svg!.getBoundingClientRect();
		return { x: event.clientX - box.x, y: event.clientY - box.y };
	};
	const inRoom = (p: Point): Point => rotate({ x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale }, -angle);

	function down(event: PointerEvent) {
		if (event.button || drag) return;
		const id = (event.target as Element).closest('[data-piece]')?.getAttribute('data-piece') ?? '';
		// At its normal size the plan has nothing to pan, so a finger beside the furniture scrolls the page.
		if (!id && zoom === 1) return;
		const start = pointer(event);
		const piece = pieces.find((p) => p.id === id);
		const at = inRoom(start);
		drag = { id, start, moved: false, grip: piece ? { x: piece.x - at.x, y: piece.y - at.y } : { x: shift.x - start.x, y: shift.y - start.y } };
		svg!.setPointerCapture(event.pointerId);
		if (id) onselect(id);
	}
	function move(event: PointerEvent) {
		if (!drag) return;
		const now = pointer(event);
		if (!drag.moved && Math.hypot(now.x - drag.start.x, now.y - drag.start.y) < 4) return;
		drag.moved = true;
		if (!drag.id) {
			shift = { x: now.x + drag.grip.x, y: now.y + drag.grip.y };
			return;
		}
		const at = inRoom(now);
		ondrag(drag.id, { x: at.x + drag.grip.x, y: at.y + drag.grip.y });
	}
	function up() {
		if (drag?.id && drag.moved) ondrop();
		drag = null;
	}
	const ARROWS: Record<string, Point> = {
		ArrowLeft: { x: -1, y: 0 },
		ArrowRight: { x: 1, y: 0 },
		ArrowUp: { x: 0, y: -1 },
		ArrowDown: { x: 0, y: 1 }
	};
	function keydown(event: KeyboardEvent, id: string) {
		if (event.metaKey || event.ctrlKey || event.altKey) return;
		const { key: pressed, shiftKey } = event;
		const way = ARROWS[pressed];
		if (way) {
			const step = shiftKey ? 0.01 : 0.05;
			onnudge(id, rotate({ x: way.x * step, y: way.y * step }, -angle));
		} else if (pressed.toLowerCase() === 'r') onturn(id, shiftKey ? -15 : 15);
		else if (pressed === 'Enter' || pressed === ' ') onselect(id);
		else return;
		event.preventDefault();
	}
	/** Safari may ignore `touch-action` inside an SVG, so a touch on furniture also stops the scroll here. */
	$effect(() => {
		const node = svg;
		if (!node) return;
		const hold = (event: TouchEvent) => {
			if (zoom > 1 || (event.target as Element).closest('[data-piece]')) event.preventDefault();
		};
		node.addEventListener('touchmove', hold, { passive: false });
		return () => node.removeEventListener('touchmove', hold);
	});

	const LETTER = 7;
	/** The name along the longer side, never upside down. A piece that is small on the screen has none. */
	function labelOf(piece: Piece, turn: number): { text: string; turn: number } | null {
		const across = piece.w * scale >= Math.min(piece.label.length * LETTER, piece.d * scale);
		const room = (across ? piece.w : piece.d) * scale - 6;
		if (room < 32 || Math.min(piece.w, piece.d) * scale < 14) return null;
		const letters = Math.floor(room / LETTER);
		const along = normal(across ? turn : turn + 90);
		return {
			text: piece.label.length <= letters ? piece.label : `${piece.label.slice(0, letters - 1)}…`,
			turn: along > 90 || along <= -90 ? along + 180 : along
		};
	}

	export const nudgeOf = (way: Point): Point => rotate(way, -angle);
	const cm = (metres: number) => Math.round(metres * 100);
</script>

<div class="stage" bind:clientWidth={width} bind:clientHeight={height}>
	<!-- Gives the stage the shape of the plan before the script runs. -->
	<svg class="shape" viewBox="0 0 {frame.w} {frame.h}" aria-hidden="true"></svg>
	{#if scale}
		<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
		<svg
			bind:this={svg}
			{width}
			{height}
			role="group"
			aria-label="Floor plan"
			aria-describedby="plan-help"
			class={['drawing', zoom > 1 && 'zoomed']}
			onpointerdown={down}
			onpointermove={move}
			onpointerup={up}
			onpointercancel={up}
		>
			{#each [['wall', plan.walls], ['opening', [...plan.openings, ...plan.doors]], ['window', plan.windows], ['door', plan.doors]] as const as [kind, segments] (kind)}
				{#each segments as s, i (i)}
					{@render line(kind, screen({ x: s.x1, y: s.y1 }), screen({ x: s.x2, y: s.y2 }))}
				{/each}
			{/each}
			{#each shown as piece (piece.id)}
				{@render furniture(piece, screen(piece), normal(piece.turn + angle))}
			{/each}
			{#each places as place, i (i)}
				{const at = $derived(screen(place))}
				{#if Math.hypot(place.x - (current?.x ?? 0), place.y - (current?.y ?? 0)) > 0.02}
					<g class="place" aria-hidden="true">
						<path d={path(corners(place).map(screen))} />
						<text x={at.x} y={at.y}>{i + 1}</text>
					</g>
				{/if}
			{/each}
			{#if comparison}
				<polygon class="alternative" points={corners(comparison).map(screen).map(({ x, y }) => `${x},${y}`).join(' ')} />
			{/if}
			{#each distances as gap, i (i)}
				{@render distance(screen(gap.from), screen(gap.to), gap.metres)}
			{/each}
		</svg>
	{/if}
	<div class="tools">
		<button class="button icon" onclick={() => setZoom(zoom / 1.5)} disabled={zoom === 1} aria-label="Zoom out">
			<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h14" /></svg>
		</button>
		<button class="button icon" onclick={() => setZoom(zoom * 1.5)} disabled={zoom >= 6} aria-label="Zoom in">
			<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h14M12 5v14" /></svg>
		</button>
	</div>
	<p id="plan-help" class="visually-hidden">
		Tab goes to the next piece. The arrow keys move it by 5 cm, with Shift by 1 cm. R turns it by 15 degrees, Shift and R
		turn it back. The buttons beside the plan do the same.
	</p>
</div>

{#snippet line(kind: string, a: Point, b: Point)}
	<line class={kind} x1={a.x} y1={a.y} x2={b.x} y2={b.y} />
{/snippet}
{#snippet furniture(piece: Piece, at: Point, turn: number)}
	<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
	<g
		data-piece={piece.id}
		class={{ piece: true, on: piece.id === selected, added: piece.added, wrong: wrong.has(piece.id) }}
		role="button"
		tabindex="0"
		aria-pressed={piece.id === selected}
		aria-label="{piece.label}, {cm(piece.w)} by {cm(piece.d)} centimetres"
		onkeydown={(event) => keydown(event, piece.id)}
	>
		<path d={path(corners(piece).map(screen))} />
		{@render name(labelOf(piece, turn), at)}
	</g>
{/snippet}
{#snippet name(label: { text: string; turn: number } | null, at: Point)}
	{#if label}<text transform="translate({at.x} {at.y}) rotate({label.turn})">{label.text}</text>{/if}
{/snippet}
{#snippet distance(a: Point, b: Point, metres: number)}
	<g class="gap" aria-hidden="true">
		<line x1={a.x} y1={a.y} x2={b.x} y2={b.y} />
		{#if Math.abs(b.x - a.x) > 48 || Math.abs(b.y - a.y) > 18}
			<text x={(a.x + b.x) / 2} y={(a.y + b.y) / 2}>{metres.toFixed(2)} m</text>
		{/if}
	</g>
{/snippet}

<style>
	.alternative {
		fill: none;
		stroke: var(--accent);
		stroke-width: 2.5;
		stroke-dasharray: 6 4;
		pointer-events: none;
	}
	.place {
		pointer-events: none;
	}
	.place path {
		fill: none;
		stroke: var(--accent);
		stroke-width: 1;
		stroke-dasharray: 2 4;
	}
	.place text {
		fill: var(--accent);
		stroke: var(--paper);
		stroke-width: 4;
		paint-order: stroke;
	}
	.stage {
		position: relative;
		overflow: hidden;
		--paper: light-dark(#f5f9f9, #1b272a);
		border-radius: var(--radius);
		background: var(--paper);
		box-shadow: var(--raise);
	}
	.stage > .shape {
		display: block;
		width: 100%;
		min-height: 12rem;
		margin-block: 52px;
		max-height: max(20rem, 62dvh);
	}
	@media (width >= 68rem) {
		.stage > .shape {
			max-height: max(26rem, calc(100dvh - 11rem));
		}
	}
	.stage > .drawing {
		position: absolute;
		inset: 0;
	}
	.stage > svg {
		display: block;
		touch-action: pan-x pan-y;
		user-select: none;
		-webkit-user-select: none;
	}
	.stage > svg.zoomed,
	.piece {
		touch-action: none;
	}
	line {
		stroke-linecap: round;
	}
	.wall {
		stroke: var(--text);
		stroke-width: 5;
	}
	.opening,
	.door {
		stroke: var(--paper);
		stroke-width: 7;
		stroke-linecap: butt;
	}
	.door {
		stroke: var(--accent);
		stroke-width: 3;
		stroke-dasharray: 6 4;
	}
	.window {
		stroke: var(--surface);
		stroke-width: 2;
	}
	.piece {
		cursor: grab;
		outline: none;
	}
	.piece path {
		fill: var(--surface);
		stroke: var(--control-line);
		stroke-width: 1;
		stroke-linejoin: round;
	}
	.piece.added path {
		stroke: var(--accent);
		stroke-dasharray: 5 3;
	}
	.piece.wrong path {
		stroke: var(--danger);
		stroke-width: 2;
	}
	.piece.on path {
		fill: var(--accent-soft);
		stroke: var(--accent);
		stroke-width: 2;
	}
	.piece.on.wrong path {
		fill: var(--danger-soft);
		stroke: var(--danger);
	}
	.piece:focus-visible path {
		stroke: var(--accent);
		stroke-width: 4;
	}
	text {
		fill: var(--text);
		font-size: 12px;
		font-weight: 550;
		text-anchor: middle;
		dominant-baseline: central;
		pointer-events: none;
	}
	.gap line {
		stroke: var(--accent);
		stroke-width: 1;
		stroke-dasharray: 3 3;
	}
	.gap text {
		fill: var(--accent);
		stroke: var(--paper);
		stroke-width: 4;
		paint-order: stroke;
		font-variant-numeric: tabular-nums;
	}
	.gap {
		pointer-events: none;
	}
	.tools {
		position: absolute;
		right: 0.75rem;
		bottom: 0.75rem;
		display: flex;
		border-radius: 2rem;
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
</style>
