<script lang="ts" module>
	const CIRCLE = 'M5 1a4 4 0 1 1 0 8 4 4 0 0 1 0-8z';

	const RING = 'M5 1.6a3.4 3.4 0 1 1 0 6.8 3.4 3.4 0 0 1 0-6.8z';

	/** A kind or a state as a form, so that no meaning depends on a colour. */
	const FORMS = {
		part: { fill: 'M1.5 1.5h7v7h-7z' },
		technology: { line: 'M2 2h6v6H2z' },
		service: { fill: CIRCLE },
		agent: { fill: 'M5 .4 9.6 5 5 9.6.4 5z' },
		queue: { fill: 'M1 1.2h8V3H1zM1 4.1h8v1.8H1zM1 7h8v1.8H1z' },
		store: { line: 'M1.6 2.6C1.6 1.7 3.1 1 5 1s3.4.7 3.4 1.6v4.8C8.4 8.3 6.9 9 5 9S1.6 8.3 1.6 7.4zM1.6 2.6c0 .9 1.5 1.6 3.4 1.6s3.4-.7 3.4-1.6' },
		stops: { line: 'm2 2 6 6M8 2 2 8' },
		loses: { fill: 'M5 1.2a3.8 3.8 0 0 0 0 7.6z', line: RING },
		// How a thing is now.
		failed: { line: 'm2 2 6 6M8 2 2 8' },
		old: { fill: 'M5 1.2a3.8 3.8 0 0 0 0 7.6z', line: RING },
		running: { fill: 'M5 3.4a1.6 1.6 0 1 1 0 3.2 1.6 1.6 0 0 1 0-3.2z', line: RING },
		ok: { fill: 'M5 2.6a2.4 2.4 0 1 1 0 4.8 2.4 2.4 0 0 1 0-4.8z' },
		off: { line: RING },
		unknown: { line: 'M2.4 5h5.2' }
	} as const satisfies Record<string, { fill?: string; line?: string }>;

	export type Form = keyof typeof FORMS;
	export const isForm = (name: string): name is Form => Object.hasOwn(FORMS, name);
</script>

<script lang="ts">
	let { form }: { form: Form } = $props();
	const { fill, line } = $derived<{ fill?: string; line?: string }>(FORMS[form]);
</script>

<svg viewBox="0 0 10 10" width="10" height="10" data-form={form} aria-hidden="true">
	{#if fill}<path d={fill} fill="currentColor" />{/if}
	{#if line}<path d={line} fill="none" stroke="currentColor" stroke-width="1.4" />{/if}
</svg>

<style>
	svg {
		flex: none;
	}

	/* Only what works moves, for less than five seconds, and only when motion is welcome. */
	@media (prefers-reduced-motion: no-preference) {
		[data-form='running'] path:last-child {
			transform-origin: center;
			animation: pulse 1.6s ease-in-out 3;
		}
	}
	@keyframes pulse {
		50% {
			opacity: 0.35;
			transform: scale(1.25);
		}
	}
</style>
