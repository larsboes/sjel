<script lang="ts">
	import { SvelteFlow, type Edge, type Node } from '@xyflow/svelte';
	import '@xyflow/svelte/dist/style.css';
	import { onMount, untrack } from 'svelte';
	import { areaAt, fields, type Placed } from '#lib/life/layout.js';
	import type { Pin } from '#lib/server/life/views.js';
	import FieldNode from './FieldNode.svelte';
	import Flight from './Flight.svelte';
	import PinNode from './PinNode.svelte';

	type Props = {
		pins: Pin[];
		placed: Placed[];
		area: string;
		arranging: boolean;
		chosen: Set<string>;
		highlighted: Set<string>;
		onopen: (id: string) => void;
		/** Only the pins that have another place, size or area now. */
		onmoved: (moved: Placed[]) => void;
	};
	let { pins, placed, area, arranging, chosen, highlighted, onopen, onmoved }: Props = $props();
	/** With a finger, a drag moves the view until the owner wants to arrange. A mouse has a wheel for the view. */
	const mouse = matchMedia('(hover: hover) and (pointer: fine)').matches;
	let flight: Flight;
	let far = $state(false);
	let edges = $state.raw<Edge[]>([]);

	const build = (): Node[] => [
		...fields(placed).filter((field) => field.area).map(({ area, box }) => ({
			id: `area-${area}`, type: 'field', position: { x: box.x, y: box.y }, width: box.width, height: box.height,
			selectable: false, draggable: false, focusable: false, zIndex: -1, data: { area }
		})),
		...placed.map(({ id, area, box }) => {
			const pin = pins.find((one) => one.id === id)!;
			return {
				id, type: 'pin', position: { x: box.x, y: box.y }, width: box.width, height: box.height, ariaLabel: pin.name, draggable: mouse || arranging,
				data: { pin, area, arranging, chosen: chosen.has(id), highlighted: highlighted.has(id), onresized: settle }
			};
		})
	];
	let nodes = $state.raw<Node[]>(untrack(build));
	$effect(() => {
		const next = build();
		untrack(() => {
			const before = new Map(nodes.map((node) => [node.id, node]));
			nodes = next.map((node) => ({ ...before.get(node.id), ...node }));
		});
	});

	/** After a drag, a resize or a key. */
	function settle() {
		const now = nodes.filter((node) => node.type === 'pin').map((node): Placed => ({
			id: node.id, area: String(node.data.area),
			box: { x: Math.round(node.position.x), y: Math.round(node.position.y), width: Math.round(node.width!), height: Math.round(node.height!) }
		}));
		const moved = now.filter(({ id, box }) => {
			const old = placed.find((pin) => pin.id === id)?.box;
			return old && (old.x !== box.x || old.y !== box.y || old.width !== box.width || old.height !== box.height);
		});
		if (moved.length) onmoved(moved.map((pin) => ({ ...pin, area: areaAt(placed, pin) })));
	}
	function key(event: KeyboardEvent) {
		const id = (event.target as HTMLElement).closest<HTMLElement>('.svelte-flow__node-pin')?.dataset.id;
		if (!id) return;
		if (event.type === 'keyup' && event.key.startsWith('Arrow')) settle();
		else if (event.type === 'keydown' && event.key === 'Enter') {
			event.preventDefault();
			onopen(id);
		}
	}

	export function show(name: string, quick = false, focus?: Set<string>) {
		const ids = nodes.filter((node) => focus?.size ? focus.has(node.id) : name && node.data.area === name).map(({ id }) => id);
		flight.show(ids.length ? ids : null, quick);
	}
	onMount(() => {
		const frame = requestAnimationFrame(() => show(area, true, highlighted));
		return () => cancelAnimationFrame(frame);
	});
</script>

<!-- svelte-ignore a11y_no_static_element_interactions (the pins inside take the focus) -->
<div onkeydown={key} onkeyup={key}>
	<!-- From far away a caption is too small to read, so only the pictures and the names of the areas stay. -->
	<SvelteFlow
		bind:nodes
		bind:edges
		class={far ? 'far' : ''}
		nodeTypes={{ pin: PinNode, field: FieldNode } as never}
		minZoom={0.1}
		maxZoom={2.5}
		panOnScroll
		zoomOnDoubleClick={false}
		nodesConnectable={false}
		deleteKey={null}
		nodeDragThreshold={4}
		attributionPosition="bottom-left"
		onmove={(_, { zoom }) => (far = zoom < 0.55)}
		onnodeclick={({ node }) => node.type === 'pin' && onopen(node.id)}
		onnodedragstop={settle}
	>
		<Flight bind:this={flight} />
	</SvelteFlow>
</div>

<style>
	div {
		width: 100%;
		height: 100%;
	}
	div :global(.svelte-flow) {
		--xy-background-color: transparent;
		--xy-attribution-background-color: transparent;
		background: none;
	}
	div :global(.svelte-flow__node) {
		-webkit-user-select: none;
		user-select: none;
		-webkit-touch-callout: none;
	}
	div :global(.svelte-flow__node:focus-visible) {
		border-radius: 1.375rem;
		outline: 3px solid var(--accent);
		outline-offset: 3px;
	}
	div :global(.svelte-flow__resize-control.handle) {
		width: 1.125rem;
		height: 1.125rem;
		border: 2px solid var(--surface);
		border-radius: 50%;
		background: var(--accent);
	}
	div :global(.svelte-flow__resize-control.line) {
		border-color: var(--accent);
	}
	div :global(.svelte-flow__attribution) {
		margin: 0 0 calc(var(--bar) + 0.25rem) 0.75rem;
		background: none;
	}
	div :global(.svelte-flow__attribution a) {
		color: var(--muted);
	}
</style>
