<script lang="ts" module>
	const CLOCK = 'M12 3.500a8.500 8.500 0 1 0 0 17 8.500 8.500 0 0 0 0-17ZM12 7.500V12l3 2';
	/** One shape for each state, so a state never depends on its colour. */
	const SHAPES: Record<string, string> = {
		cancelling: 'M7 7h10v10H7Z',
		passed: 'm5 12.500 4.500 4.500L19 7.500',
		failed: 'M12 4 21 19.500H3ZM12 10v4M12 16.800v.01',
		interrupted: 'M12 3.500a8.500 8.500 0 1 0 0 17 8.500 8.500 0 0 0 0-17ZM8 12h8',
		timeout: CLOCK,
		expired: CLOCK,
		cancelled: 'm6 6 12 12M18 6 6 18'
	};
	const UNKNOWN = 'M6 12h.01M12 12h.01M18 12h.01';
</script>

<script lang="ts">
	let { state }: { state: string } = $props();
</script>

<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={SHAPES[state] ?? UNKNOWN} /></svg>
