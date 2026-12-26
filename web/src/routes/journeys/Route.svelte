<script lang="ts">
	import type { Option, Time } from '#lib/server/journeys/view.js';
	import { duration } from './device.js';

	/** Each stop of a journey with its times, the trains between them and the time for each change. */
	let { option }: { option: Option } = $props();

	type Row =
		| { kind: 'stop'; name: string; arr?: Time; dep?: Time; change?: { minutes: number; short: boolean; walkTo?: string } }
		| { kind: 'ride'; line: string; minutes: number }
		| { kind: 'walk'; text: string };

	const rows = $derived.by(() => {
		const rows: Row[] = [];
		const { parts } = option;
		parts.forEach((part, index) => {
			if (part.kind === 'walk') {
				rows.push({ kind: 'walk', text: `Walk ${duration(part.minutes)} from ${part.from} to ${part.to}` });
			} else if (part.kind === 'ride') {
				const before = parts[index - 1];
				if (before?.kind !== 'change' || before.walkTo) rows.push({ kind: 'stop', name: part.from, dep: part.dep });
				rows.push({ kind: 'ride', line: part.line, minutes: part.minutes });
				const after = parts[index + 1];
				if (after?.kind !== 'change') rows.push({ kind: 'stop', name: part.to, arr: part.arr });
				else {
					const next = parts[index + 2];
					const leaves = next?.kind === 'ride' && !after.walkTo ? next.dep : undefined;
					rows.push({ kind: 'stop', name: after.at, arr: part.arr, dep: leaves, change: after });
				}
			}
		});
		return rows;
	});
</script>

{#snippet at(time: Time)}
	{#if time.planned}<s><span class="visually-hidden">planned </span>{time.planned}</s>{/if}
	<span class={{ warn: time.planned }}>{time.clock}</span>
{/snippet}

<ol role="list">
	{#each rows as row, index (index)}
		{#if row.kind === 'stop'}
			<li class="stop">
				<span class="time">
					{#if row.arr}<span>{@render at(row.arr)}</span>{/if}
					{#if row.dep}<span>{#if row.arr}<span class="visually-hidden">leaves </span>{/if}{@render at(row.dep)}</span>{/if}
				</span>
				<span>
					<span class="name">{row.name}</span>
					{#if row.change}
						<span class={['change', row.change.short ? 'warn' : 'muted']}>
							{duration(row.change.minutes)} to change{row.change.short ? ', very short' : ''}{row.change.walkTo
								? `, walk to ${row.change.walkTo}`
								: ''}
						</span>
					{/if}
				</span>
			</li>
		{:else if row.kind === 'ride'}
			<li class="ride">
				<span class="line">{row.line}</span> <span class="muted">{duration(row.minutes)}</span>
			</li>
		{:else}
			<li class="ride walk"><span class="muted">{row.text}</span></li>
		{/if}
	{/each}
</ol>

<style>
	li {
		position: relative;
		padding-left: 5rem;
	}
	/* The line between the stops, and a dot for each stop. */
	li::before {
		content: '';
		position: absolute;
		inset: 0 auto 0 3.75rem;
		width: 2px;
		background: var(--accent);
	}
	li.walk::before {
		background: none;
		border-left: 2px dotted var(--control-line);
	}
	li.stop:first-child::before {
		top: 0.75rem;
	}
	li.stop:last-child::before {
		bottom: calc(100% - 0.75rem);
	}
	.stop::after {
		content: '';
		position: absolute;
		top: 0.4375rem;
		left: calc(3.75rem + 1px - 0.3125rem);
		width: 0.625rem;
		height: 0.625rem;
		border: 2px solid var(--accent);
		border-radius: 50%;
		background: var(--surface);
	}
	.stop {
		min-height: 1.5rem;
	}
	.time {
		position: absolute;
		left: 0;
		width: 2.875rem;
		font-variant-numeric: tabular-nums;
	}
	.time > span,
	.change {
		display: block;
	}
	.change {
		font-size: 0.875rem;
		line-height: 1.5rem;
	}
	.ride {
		padding-block: 0.5rem;
		font-size: 0.9375rem;
	}
	.line {
		font-weight: 550;
	}
	.warn {
		color: var(--warn);
	}
	s {
		display: block;
		color: var(--muted);
		font-size: 0.8125rem;
	}
</style>
