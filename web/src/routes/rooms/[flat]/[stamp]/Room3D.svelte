<script lang="ts">
	import { onMount } from 'svelte';
	import type { Piece, Point } from '../../plan.js';
	import type { Photoreal, Space } from '../../space.js';
	import type { Colours, Look, RoomScene } from './scene.js';

	type Props = {
		space: Space;
		pieces: Piece[];
		selected: string;
		/** The furniture that differs from the scan. */
		changed: Set<string>;
		wrong: Set<string>;
		look: Look;
		/** The address of the photoreal file, or an empty text. */
		splat: string;
		start: Photoreal['start'];
		onselect: (id: string) => void;
		ondrag: (id: string, to: Point) => void;
		ondrop: () => void;
	};
	let { space, pieces, selected, changed, wrong, look, splat, start, onselect, ondrag, ondrop }: Props = $props();

	let canvas = $state<HTMLCanvasElement>();
	let probe = $state<HTMLElement>();
	let scene = $state.raw<RoomScene>();
	let inside = $state(false);
	let problem = $state('');
	let loading = $state(false);
	let asked = false;

	/** Solid colours only: the scene leaves out transparency, so a translucent grey would become nearly black. */
	const PALETTE: Record<keyof Colours, string> = {
		wall: 'light-dark(#dfe7e8, #46575a)',
		floor: 'var(--surface)',
		line: 'var(--control-line)',
		piece: 'light-dark(#cfdadb, #5a6c6f)',
		accent: 'var(--accent)',
		danger: 'var(--danger)',
		text: 'var(--text)'
	};
	/** The browser resolves light and dark, so the scene gets plain colours. */
	function colours(): Colours {
		const read = (value: string) => {
			probe!.style.color = value;
			return getComputedStyle(probe!).color;
		};
		return Object.fromEntries(Object.entries(PALETTE).map(([key, value]) => [key, read(value)])) as Colours;
	}

	onMount(() => {
		let gone = false;
		const dark = matchMedia('(prefers-color-scheme: dark)');
		const repaint = () => scene?.setColours(colours());
		const theme = new MutationObserver(repaint);
		(async () => {
			const { RoomScene } = await import('./scene.js');
			if (gone) return;
			scene = new RoomScene(canvas!, space, start, colours(), {
				select: (id) => onselect(id),
				drag: (id, to) => ondrag(id, to),
				drop: () => ondrop()
			});
			dark.addEventListener('change', repaint);
			theme.observe(document.documentElement, { attributeFilter: ['data-theme'] });
		})().catch((error) => {
			console.warn(error);
			problem = 'This browser cannot show the room in 3D. The plan still works.';
		});
		return () => {
			gone = true;
			dark.removeEventListener('change', repaint);
			theme.disconnect();
			scene?.dispose();
		};
	});

	$effect(() => scene?.setFurniture(pieces, changed, wrong, selected));
	$effect(() => scene?.setLook(look));
	$effect(() => scene?.setInside(inside));
	$effect(() => {
		if (!scene || look === 'model' || asked) return;
		asked = true;
		loading = true;
		scene
			.loadSplat(splat)
			.catch((error) => {
				console.warn(error);
				problem = 'The photoreal view did not load. Try again later.';
				asked = false;
			})
			.finally(() => (loading = false));
	});

	export const nudgeOf = (way: Point): Point => scene?.nudgeOf(way) ?? way;
</script>

<div class="stage" data-look={look} data-ready={scene && !loading && !problem ? '' : undefined}>
	<span bind:this={probe} hidden></span>
	<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
	<canvas bind:this={canvas} tabindex="0" aria-label="The room in 3D" aria-describedby="space-help"></canvas>
	{#if problem}
		<p class="notice over" role="alert">{problem}</p>
	{:else if loading || !scene}
		<p class="over small muted" role="status">Loading the room…</p>
	{/if}
	<div class="tools">
		<button class="button quiet" aria-pressed={inside} onclick={() => (inside = !inside)}>{inside ? 'From outside' : 'Walk inside'}</button>
		<button class="button icon" aria-label="Back to the start" onclick={() => scene?.reset()}>
			<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 12a8 8 0 1 0 2.5-5.8M4 4v5h5" /></svg>
		</button>
	</div>
	<p id="space-help" class="visually-hidden">
		The arrow keys turn the room. Inside, they walk and turn, and W, A, S and D walk. The Plan view moves furniture with the keyboard.
	</p>
</div>
<p class="small muted hint">
	{inside ? 'Drag to look around. Tap the floor to go there.' : 'Drag to turn, pinch or scroll to zoom.'}
	{!inside && look !== 'photo' ? 'Tap a piece, then drag it.' : ''}
</p>

<style>
	.stage {
		position: relative;
		overflow: hidden;
		height: max(20rem, 62dvh);
		border-radius: 1rem;
		background: var(--fill);
	}
	@media (width >= 68rem) {
		.stage {
			height: max(26rem, calc(100dvh - 15rem));
		}
	}
	canvas {
		position: absolute;
		inset: 0;
		width: 100%;
		height: 100%;
		touch-action: none;
		user-select: none;
		-webkit-user-select: none;
	}
	canvas:focus-visible {
		border-radius: 1rem;
		outline-offset: -2px;
	}
	.over {
		position: absolute;
		inset: 0.75rem 0.75rem auto;
		pointer-events: none;
	}
	.hint {
		margin-top: 0.5rem;
	}
	.tools {
		position: absolute;
		right: 0.5rem;
		bottom: 0.5rem;
		display: flex;
		border-radius: var(--radius-small);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
</style>
