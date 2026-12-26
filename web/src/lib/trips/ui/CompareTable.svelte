<script lang="ts" module>
	export const UNKNOWN = 'Not known';
</script>

<script lang="ts">
	import type { Snippet } from 'svelte';

	type Column = { id: string; title: string; href?: string; /** The one that is in the plan now. */ main?: boolean };
	type Props = {
		columns: Column[];
		/** A row shows when at least one column has a value. */
		rows: { label: string; values: (string | string[])[] }[];
		onopen?: (id: string) => void;
		/** Below each column. */
		action?: Snippet<[string]>;
	};
	let { columns, rows, onopen, action }: Props = $props();
	const isEmpty = (value: string | string[]) => !value.length || value === UNKNOWN;
	const filled = $derived(rows.filter((row) => !row.values.every(isEmpty)));
</script>

<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_redundant_roles (more options than fit scroll sideways, also with the keyboard. Safari can drop the roles of a table when the narrow layout changes its display.) -->
<div class="scroll" tabindex="0" role="group" aria-label="Options">
	<table role="table" class={{ pairs: columns.length > 3 }}>
		<thead role="rowgroup">
			<tr role="row">
				<td role="cell"></td>
				{#each columns as { id, title, href, main } (id)}
					<th scope="col" role="columnheader" class={{ main }}>
						{#if href}<a class="open" {href}>{title}</a>{:else}<button type="button" class="open" onclick={() => onopen?.(id)}>{title}</button>{/if}
					</th>
				{/each}
			</tr>
		</thead>
		<tbody role="rowgroup">
			{#each filled as { label, values } (label)}
				<tr role="row">
					<th scope="row" role="rowheader">{label}</th>
					{#each values as value, i (columns[i]!.id)}
						<td role="cell" class={{ main: columns[i]!.main, muted: isEmpty(value) }}>
							<span class="of" aria-hidden="true">{columns[i]!.title}</span>
							{#if typeof value === 'string' || !value.length}{value.length ? value : 'None'}
							{:else}<ul>{#each value as line, n (n)}<li>{line}</li>{/each}</ul>{/if}
						</td>
					{/each}
				</tr>
			{/each}
			{#if action}
				<tr role="row">
					<th scope="row" role="rowheader"><span class="visually-hidden">Choice</span></th>
					{#each columns as { id, title, main } (id)}<td role="cell" class={{ main }}><span class="of" aria-hidden="true">{title}</span>{@render action(id)}</td>{/each}
				</tr>
			{/if}
		</tbody>
	</table>
</div>

<style>
	.scroll {
		overflow-x: auto;
		container-type: inline-size;
		/* As wide as the screen on a phone, and never wider. */
		--out: min(1.25rem, var(--gutter));
		margin-inline: calc(-1 * var(--out));
		padding: 0 var(--out) 0.5rem;
	}
	table {
		border-collapse: separate;
		border-spacing: 0;
		width: 100%;
	}
	th,
	td {
		min-width: 8.5rem;
		padding: 0.625rem 0.75rem;
		text-align: left;
		vertical-align: top;
		font-variant-numeric: tabular-nums;
		overflow-wrap: break-word;
	}
	th[scope='row'],
	thead td {
		min-width: 0;
		padding-left: 0;
		color: var(--muted);
		font-size: 0.8125rem;
		font-weight: 500;
		line-height: 1.5rem;
	}
	ul {
		display: grid;
		gap: 0.375rem;
		margin: 0;
		padding: 0;
		list-style: none;
	}
	.main {
		background: var(--fill);
	}
	thead .main {
		border-radius: var(--radius) var(--radius) 0 0;
	}
	tbody tr:last-child .main {
		border-radius: 0 0 var(--radius) var(--radius);
	}
	.open {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		padding: 0;
		border: 0;
		background: none;
		color: var(--text);
		font-weight: 620;
		text-align: start;
		text-decoration: underline;
		text-decoration-color: var(--line);
		text-underline-offset: 0.2em;
		cursor: pointer;
	}
	.of {
		display: none;
	}
	/* On a phone each label stands above its values, and the values share the width. */
	@container (width < 40rem) {
		table,
		thead,
		tbody {
			display: block;
		}
		/* The text lines up with the page, and the fill of the main option has room. */
		table {
			width: auto;
			margin-inline: -0.5rem;
		}
		tr {
			display: flex;
			flex-wrap: wrap;
			padding-block: 0.625rem;
			border-top: 1px solid var(--line);
		}
		thead tr {
			padding-top: 0;
			border-top: 0;
		}
		thead td {
			display: none;
		}
		th,
		td,
		thead .main,
		tbody tr:last-child .main {
			flex: 1 1 0;
			min-width: 0;
			padding: 0.25rem 0.5rem;
			border-radius: var(--radius-small);
			font-size: 0.9375rem;
			overflow-wrap: anywhere;
		}
		th[scope='row'] {
			flex-basis: 100%;
			padding: 0 0.5rem;
			font-size: 0.8125rem;
		}
		/* Four columns are too narrow to read, so the values stand in pairs, each with its name. */
		.pairs :is(th[scope='col'], td) {
			flex-basis: 50%;
		}
		.pairs .of {
			display: block;
			color: var(--muted);
			font-size: 0.75rem;
			line-height: 1.35;
		}
	}
</style>
