<script lang="ts">
	import { blocksOf, type Span } from '../note.js';

	let { of }: { of: string } = $props();
	const blocks = $derived(blocksOf(of));
</script>

{#snippet inline(spans: Span[])}{#each spans as { text, style, href }, i (i)}{#if href}<a {href} rel="noreferrer"
				>{text}</a
			>{:else if style}<strong>{text}</strong>{:else}{text}{/if}{/each}{/snippet}

<div class="note">
	{#each blocks as block, i (i)}
		{#if block.type === 'heading'}
			<p class="heading">{@render inline(block.spans)}</p>
		{:else if block.type === 'text'}
			<p>{@render inline(block.spans)}</p>
		{:else if block.type === 'list'}
			<ul>
				{#each block.items as item, n (n)}<li class={`depth-${item.depth}`}>{@render inline(item.spans)}</li>{/each}
			</ul>
		{:else if block.type === 'table'}
			<!-- svelte-ignore a11y_no_noninteractive_tabindex (a wide table scrolls, also with the keyboard) -->
			<div class="scroll" role="group" aria-label="Table" tabindex="0">
				<table>
					<thead><tr>{#each block.head as cell, n (n)}<th scope="col">{@render inline(cell)}</th>{/each}</tr></thead>
					<tbody>
						{#each block.rows as row, r (r)}
							<tr>{#each row as cell, n (n)}<td>{@render inline(cell)}</td>{/each}</tr>
						{/each}
					</tbody>
				</table>
			</div>
		{:else}
			<pre>{block.text}</pre>
		{/if}
	{/each}
</div>

<style>
	.note {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
		max-width: 42rem;
		overflow-wrap: anywhere;
	}
	p {
		white-space: pre-line;
	}
	.heading,
	strong {
		font-weight: 600;
	}
	ul {
		display: grid;
		gap: 0.25rem;
		padding-left: 1.125rem;
		list-style: disc;
	}
	li::marker {
		color: var(--muted);
	}
	.depth-1 {
		margin-left: 1.125rem;
	}
	.depth-2 {
		margin-left: 2.25rem;
	}
	.scroll {
		overflow-x: auto;
	}
	table {
		border-collapse: collapse;
		font-size: 0.9375rem;
		overflow-wrap: normal;
	}
	th,
	td {
		padding: 0.375rem 1.25rem 0.375rem 0;
		border-bottom: 1px solid var(--line);
		text-align: left;
		vertical-align: top;
	}
	th {
		color: var(--muted);
		font-weight: 500;
	}
	pre {
		margin: 0;
		overflow-x: auto;
		font: 0.875rem/1.5 ui-monospace, Menlo, monospace;
	}
</style>
