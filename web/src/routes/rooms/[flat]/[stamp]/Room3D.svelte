<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import type { Piece, Point } from '../../plan.js';
	import type { Photoreal, Space } from '../../space.js';
	import type { Colours, Look, RoomScene, Viewpoint } from './scene.js';

	type Props = {
		space: Space;
		pieces: Piece[];
		selected: string;
		/** The furniture that differs from the scan. */
		changed: Set<string>;
		wrong: Set<string>;
		/** The colour of an item or wish, by its ID. */
		tints: Record<string, string>;
		look: Look;
		/** The address of the photoreal file, or an empty text. */
		splat: string;
		start: Photoreal['start'];
		onselect: (id: string) => void;
		/** Without it, the room only shows. */
		ondrag?: (id: string, to: Point) => void;
		ondrop?: () => void;
		/** A second room beside this one shares `inside` and follows the viewpoint. */
		inside?: boolean;
		onview?: (view: Viewpoint) => void;
		tools?: boolean;
	};
	let { space, pieces, selected, changed, wrong, tints, look, splat, start, onselect, ondrag, ondrop, inside = $bindable(look !== 'model'), onview, tools = true }: Props = $props();

	const help = $props.id();
	let canvas = $state<HTMLCanvasElement>();
	let probe = $state<HTMLElement>();
	let scene = $state.raw<RoomScene>();
	let problem = $state('');
	let loading = $state(false);
	let asked = false;
	let failed = $state(false);
	const unavailable = $derived(failed && look !== 'model');

	const PALETTE = {
		line: 'var(--control-line)',
		accent: 'var(--accent)',
		danger: 'var(--danger)',
		text: 'var(--text)',
		sign: 'var(--surface)'
	};
	/** The browser resolves light and dark. The scene leaves out transparency, so these must be solid colours. */
	function colours(): Colours {
		const read = (value: string) => {
			probe!.style.color = value;
			return getComputedStyle(probe!).color;
		};
		const { line, accent, danger, text, sign } = PALETTE;
		return {
			line: read(line),
			accent: read(accent),
			danger: read(danger),
			text: read(text),
			sign: read(sign),
			dark: read('light-dark(#ffffff, #000000)') === 'rgb(0, 0, 0)'
		};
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
				drag: ondrag && ((id, to) => ondrag(id, to)),
				drop: () => ondrop?.(),
				view: onview && ((view) => onview(view))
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

	$effect(() => scene?.setFurniture(pieces, changed, wrong, selected, tints));
	/** The photos were taken inside, so from outside they are only a cloud. The model reads best from outside. */
	let before = untrack(() => look);
	$effect(() => {
		if (look === before) return;
		if (look === 'model' || before === 'model') inside = look !== 'model';
		before = look;
	});
	$effect(() => scene?.setLook(look));
	$effect(() => scene?.setInside(inside));
	$effect(() => {
		if (!scene || look === 'model' || asked || failed) return;
		asked = true;
		loading = true;
		scene
			.loadSplat(splat)
			.catch((error) => {
				console.warn(error);
				failed = true;
				asked = false;
			})
			.finally(() => (loading = false));
	});

	export const nudgeOf = (way: Point): Point => scene?.nudgeOf(way) ?? way;
	export const setView = (view: Viewpoint): void => scene?.setView(view);
</script>

<div class="stage" data-look={look} data-ready={scene && !problem && !unavailable && (look === 'model' || !loading) ? '' : undefined}>
	<span bind:this={probe} hidden></span>
	<!-- svelte-ignore a11y_no_noninteractive_tabindex -->
	<canvas bind:this={canvas} tabindex="0" aria-label="The room in 3D" aria-describedby={help}></canvas>
	{#if problem}
		<p class="notice over" role="alert">{problem}</p>
	{:else if unavailable}
		<div class="notice over" role="alert">
			<p>The Gaussian splat could not load. Model and Plan still work.</p>
			<button class="button" onclick={() => (failed = false)}>Retry splat</button>
		</div>
	{:else if !scene || (loading && look !== 'model')}
		<p class="over small muted" role="status">{look === 'model' ? 'Loading the room…' : 'Loading the Gaussian splat…'}</p>
	{/if}
	{#if tools}
		<div class="tools">
			<button class="button quiet" aria-pressed={inside} onclick={() => (inside = !inside)}>{inside ? 'From outside' : 'Walk inside'}</button>
			<button class="button icon" aria-label="Back to the start" onclick={() => scene?.reset()}>
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 12a8 8 0 1 0 2.5-5.8M4 4v5h5" /></svg>
			</button>
		</div>
		<p class="small hint">
			{inside ? 'Drag to look around. Tap the floor to go there.' : 'Drag to turn, pinch or scroll to zoom.'}
			{!inside && look !== 'photo' && ondrag ? 'Tap a piece, then drag it.' : ''}
		</p>
	{/if}
	<p id={help} class="visually-hidden">
		The arrow keys turn the room. Inside, they walk and turn, and W, A, S and D walk. The Plan view moves furniture with the keyboard.
	</p>
</div>


<style>
	.stage {
		position: relative;
		overflow: hidden;
		height: max(22rem, 64dvh);
		border-radius: var(--radius);
		background: radial-gradient(ellipse at 50% 38%, light-dark(#ffffff, #2a3a3e), light-dark(rgb(255 255 255 / 0.45), rgb(20 30 33 / 0.55)));
		box-shadow: var(--raise);
	}
	@media (width >= 68rem) {
		.stage {
			height: max(28rem, calc(100dvh - 13rem));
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
		border-radius: var(--radius);
		outline-offset: -2px;
	}
	.over {
		position: absolute;
		inset: 50% 0.75rem auto;
		text-align: center;
		pointer-events: none;
	}
	.over button {
		pointer-events: auto;
	}
	.hint {
		position: absolute;
		bottom: 1.125rem;
		left: 1.125rem;
		max-width: calc(100% - 15rem);
		padding: 0.25rem 0.75rem;
		border-radius: 1rem;
		background: var(--glass);
		pointer-events: none;
	}
	@media (width < 48rem) {
		.hint {
			bottom: 4.25rem;
			max-width: calc(100% - 2.25rem);
		}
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
