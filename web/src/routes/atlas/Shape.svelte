<script lang="ts" module>
	const CIRCLE = 'M5 1a4 4 0 1 1 0 8 4 4 0 0 1 0-8z';

	/** A kind or a state as a form, so that no meaning depends on a colour. */
	const FORMS = {
		part: { fill: 'M1.5 1.5h7v7h-7z' },
		technology: { line: 'M2 2h6v6H2z' },
		service: { fill: CIRCLE },
		agent: { fill: 'M5 .4 9.6 5 5 9.6.4 5z' },
		queue: { fill: 'M1 1.2h8V3H1zM1 4.1h8v1.8H1zM1 7h8v1.8H1z' },
		store: { line: 'M1.6 2.6C1.6 1.7 3.1 1 5 1s3.4.7 3.4 1.6v4.8C8.4 8.3 6.9 9 5 9S1.6 8.3 1.6 7.4zM1.6 2.6c0 .9 1.5 1.6 3.4 1.6s3.4-.7 3.4-1.6' },
		stops: { line: 'm2 2 6 6M8 2 2 8' },
		loses: { fill: 'M5 1.2a3.8 3.8 0 0 0 0 7.6z', line: 'M5 1.6a3.4 3.4 0 1 1 0 6.8 3.4 3.4 0 0 1 0-6.8z' },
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
</style>
