<script lang="ts">
	import { useSvelteFlow } from '@xyflow/svelte';

	const flow = useSvelteFlow();
	/** Shows these nodes between the bars of the page, or all of them. */
	export function show(ids: string[] | null, quick = false) {
		const wide = matchMedia('(width >= 56rem)').matches;
		const still = quick || matchMedia('(prefers-reduced-motion: reduce)').matches;
		void flow.fitView({
			nodes: ids?.map((id) => ({ id })),
			duration: still ? 0 : 600,
			maxZoom: 1.25,
			padding: { top: '140px', bottom: wide ? '90px' : '160px', left: '16px', right: '16px' }
		});
	}
</script>
