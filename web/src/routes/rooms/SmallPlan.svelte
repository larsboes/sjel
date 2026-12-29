<script lang="ts">
	import { corners, mainAngle, rotate, type Piece, type Point, type Segment } from './plan.js';
	import { hull } from './space.js';

	/** A picture of a home from above, turned straight. It takes no input. */
	let { walls, pieces, ground }: { walls: Segment[]; pieces: Piece[]; ground: Point[][] } = $props();
	const MARGIN = 0.15;
	const angle = $derived(mainAngle(walls));
	const straight = (p: Point) => rotate(p, -angle);
	const path = (points: Point[]) => `M${points.map(straight).map((p) => `${p.x.toFixed(3)} ${p.y.toFixed(3)}`).join('L')}Z`;
	const ends = (s: Segment): Point[] => [{ x: s.x1, y: s.y1 }, { x: s.x2, y: s.y2 }];
	const view = $derived.by(() => {
		const all = walls.flatMap(ends).map(straight);
		const [xs, ys] = [all.map((p) => p.x), all.map((p) => p.y)];
		const [x, y] = [Math.min(...xs) - MARGIN, Math.min(...ys) - MARGIN];
		return `${x} ${y} ${Math.max(...xs) + MARGIN - x} ${Math.max(...ys) + MARGIN - y}`;
	});
	const floors = $derived(ground.length ? ground : [hull(walls)]);
</script>

<svg viewBox={view} aria-hidden="true">
	{#each floors as floor, i (i)}<path class="floor" d={path(floor)} />{/each}
	{#each pieces as piece (piece.id)}<path class="piece" d={path(corners(piece))} />{/each}
	{#each walls as wall, i (i)}
		<path class="wall" d={path(ends(wall))} />
	{/each}
</svg>

<style>
	svg {
		display: block;
		width: 100%;
		height: 100%;
	}
	.floor {
		fill: light-dark(#ecdcc6, #6b5a47);
	}
	.piece {
		fill: light-dark(#ffffff, #93a5a6);
		stroke: light-dark(#a99a86, #37474a);
		stroke-width: 0.02;
		stroke-linejoin: round;
	}
	.wall {
		stroke: light-dark(#3b4a4d, #dfe6e5);
		stroke-width: 0.1;
		stroke-linecap: round;
	}
</style>
