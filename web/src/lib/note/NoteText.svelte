<script lang="ts">
	import Inside from './NoteText.svelte';
	import { blocksOf, type Block, type Span } from './note.js';

	/** With `sections`, the headings of the note are headings of the page. */
	let { of, sections = false, ontick }: { of: string | Block[]; sections?: boolean; /** With it, the boxes can change. It answers whether the change was saved. */ ontick?: (line: number, done: boolean) => Promise<boolean> } = $props();
	const blocks = $derived(typeof of === 'string' ? blocksOf(of) : of);
</script>

{#snippet inline(spans: Span[])}{#each spans as { text, style, href }, i (i)}{#if href}<a {href} rel="noreferrer"
				>{text}</a
			>{:else if style === 'code'}<code>{text}</code>{:else if style === 'em'}<em>{text}</em>{:else if style}<strong>{text}</strong>{:else}{text}{/if}{/each}{/snippet}

<div class="note">
	{#each blocks as block, i (i)}
		{#if block.type === 'heading' && sections}
			<svelte:element this={block.level < 3 ? 'h2' : 'h3'}>{@render inline(block.spans)}</svelte:element>
		{:else if block.type === 'heading'}
			<p class="heading">{@render inline(block.spans)}</p>
		{:else if block.type === 'text'}
			<p>{@render inline(block.spans)}</p>
		{:else if block.type === 'list'}
			<ul>
				{#each block.items as { spans, depth, mark, done, line }, n (n)}
					<li class={[`depth-${depth}`, { plain: mark || done !== undefined, done, ticks: ontick && done !== undefined }]}>
						{#if ontick && done !== undefined && line !== undefined}
							<input
								type="checkbox"
								checked={done}
								aria-label={spans.map((s) => s.text).join('')}
								onchange={async ({ currentTarget: box }) => {
									if (!(await ontick(line, box.checked))) box.checked = !box.checked;
								}}
							/>
							<span>{#if mark}{mark}{' '}{/if}{@render inline(spans)}</span>
						{:else}{#if mark}{mark}{' '}{/if}{#if done !== undefined}<span class="box" role="img" aria-label={done ? 'Done' : 'Open'}></span>{/if}{@render inline(spans)}{/if}
					</li>
				{/each}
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
		{:else if block.type === 'quote'}
			<blockquote>
				{#if block.title.length}<p class="heading">{@render inline(block.title)}</p>{/if}
				{#if block.blocks.length}<Inside of={block.blocks} {ontick} />{/if}
			</blockquote>
		{:else if block.type === 'rule'}
			<hr />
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
	h2:not(:first-child) {
		margin-top: 1rem;
	}
	h3:not(:first-child) {
		margin-top: 0.5rem;
	}
	/* The number or the box takes the place of the bullet. */
	.plain {
		margin-left: -1.125rem;
		list-style: none;
	}
	.plain.depth-1 {
		margin-left: 0;
	}
	.plain.depth-2 {
		margin-left: 1.125rem;
	}
	.done {
		color: var(--muted);
	}
	.box {
		display: inline-block;
		width: 0.8125rem;
		height: 0.8125rem;
		margin-right: 0.5rem;
		border: 1.5px solid var(--control-line);
		border-radius: 0.25rem;
		vertical-align: -0.0625rem;
	}
	.done .box {
		border-color: var(--accent);
		background: var(--accent);
	}
	.ticks {
		display: flex;
		align-items: baseline;
		gap: 0.75rem;
		padding-block: 0.375rem;
	}
	.ticks input {
		flex: none;
		width: 1.125rem;
		height: 1.125rem;
		accent-color: var(--accent);
		translate: 0 0.1875rem;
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
	td {
		white-space: pre-line;
	}
	blockquote {
		display: grid;
		gap: 0.375rem;
		margin: 0;
		padding: 0.75rem 1rem;
		border-radius: var(--radius-small);
		background: var(--fill);
	}
	hr {
		width: 100%;
		margin: 0.25rem 0;
		border: 0;
		border-top: 1px solid var(--line);
	}
	pre {
		margin: 0;
		overflow-x: auto;
		font: 0.875rem/1.5 ui-monospace, Menlo, monospace;
	}
</style>
