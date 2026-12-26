<script lang="ts">
	import { valueText, type Custom, type Values } from '../custom.js';

	let { custom, values }: { custom: Custom; values: Values | undefined } = $props();
	const filled = $derived(custom.fields.filter((f) => values && Object.hasOwn(values, f.id)));
</script>

{#if filled.length}
	<dl>
		{#each filled as field (field.id)}
			{const value = $derived(values![field.id])}
			<div>
				<dt class="muted small">{field.name}</dt>
				<dd>{#if field.type === 'link'}<a class="link" href={String(value)} rel="noreferrer">{URL.parse(String(value))?.hostname ?? value}</a>{:else}{valueText(field, value)}{/if}</dd>
			</div>
		{/each}
	</dl>
{/if}

<style>
	dl {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(8.5rem, 1fr));
		gap: 0.75rem 1rem;
		margin: 0;
	}
	dd {
		margin: 0;
		overflow-wrap: anywhere;
		white-space: pre-line;
	}
	.link {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
	}
</style>
