<script lang="ts">
	import type { Queue } from '#lib/queue/model.js';
	import { machine, timeline, type Bar, type Groups } from '#lib/queue/view.js';

	let { queue, groups, now }: { queue: Queue; groups: Groups; now: number } = $props();

	const limits = $derived(queue.limits);
	const plan = $derived(timeline(queue, groups, now));
	const machines = $derived(queue.nodes.map((node) => ({ ...machine(node, limits, now), lane: plan.lanes.get(node.name)! })));
	const dashed = $derived(machines.some(({ lane }) => lane.bars.some(({ waiting }) => waiting)));

	/** The temperature scale starts at a warm room and ends a little above the upper limit. */
	const COLDEST = 25;
	const onScale = (degrees: number, stop: number) =>
		Math.min(100, Math.max(0, ((degrees - COLDEST) / (stop + 7 - COLDEST)) * 100));
	/** A label stands in its bar. When it does not fit, it stands after the bar, or before a late one. */
	function place({ label, left, width }: Bar): { left?: string; right?: string } {
		const needed = 2.5 + 1.15 * label.length;
		if (width === null || width > needed) return { left: `${left}%` };
		return left + width + needed < 100 ? { left: `${left + width}%` } : { right: `${100 - left}%` };
	}
</script>

{#snippet figure(value: string | number | null)}
	{#if value === null}<span aria-hidden="true">–</span><span class="visually-hidden">unknown</span>{:else}{value}{/if}
{/snippet}

<section class="panel block">
	<div class="head">
		<h2>Machines</h2>
		{#if dashed}
			<span class="legend small muted" aria-hidden="true"><i></i>running <i class="waiting"></i>waiting, estimated</span>
		{/if}
	</div>
	<div class="chart">
		{#if plan.marks.length}
			<div class="axis small muted number" aria-hidden="true">
				{#each plan.marks as { at, label } (label)}<span style:left="{at}%">{label}</span>{/each}
			</div>
		{/if}
		<ul role="list">
			{#each machines as { name, state, stateText, blocked, notes, figures, lane } (name)}
				<li>
					<div class="machine">
						<span class="name">{name}</span>
						<span class={['state small', state]}><i></i>{stateText}</span>
						{#if figures}
							<span class="readings small number">
								<span>Load {@render figure(figures.load)}</span>
								<span class={figures.heat}>{@render figure(figures.temperature)} °C</span>
								<span>{@render figure(figures.freeGb)} GB free</span>
							</span>
							{#if figures.temperature !== null && limits}
								<span class={['heat', figures.heat]} aria-hidden="true">
									<b style:width="{onScale(figures.temperature, limits.stopC)}%"></b>
									<i style:left="{onScale(limits.holdC, limits.stopC)}%"></i>
									<i style:left="{onScale(limits.stopC, limits.stopC)}%"></i>
								</span>
							{/if}
						{/if}
						{#if blocked}<span class="note blocked small">No new jobs: {blocked}</span>{/if}
						{#if notes.length}<span class="note small">{notes.join(' · ')}</span>{/if}
					</div>
					<!-- A picture of the lists below, which say the same in words. -->
					<div class="lane small" aria-hidden="true">
						{#each plan.marks as { at, label } (label)}<span class="line" style:left="{at}%"></span>{/each}
						{#each lane.bars as bar (bar.id)}
							<div class="slot">
								<span
									class={['bar', { waiting: bar.waiting, endless: bar.width === null }]}
									style:left="{bar.left}%"
									style:width={bar.width === null ? undefined : `${bar.width}%`}
								></span>
								<span class="label" style:left={place(bar).left} style:right={place(bar).right}>{bar.label}</span>
							</div>
						{:else}
							{#if state === 'on'}<span class="free muted">No job here</span>{/if}
						{/each}
						{#if lane.hidden}<span class="free muted">and {lane.hidden} more</span>{/if}
					</div>
				</li>
			{/each}
		</ul>
	</div>
</section>

<style>
	.head {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	.legend,
	.axis,
	.lane,
	.heat {
		display: none;
	}
	li {
		border-top: 1px solid var(--line);
	}
	.machine {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.625rem;
		padding-block: 0.5rem;
	}
	.state {
		display: inline-flex;
		align-items: center;
		gap: 0.375rem;
		color: var(--muted);
	}
	.state i {
		width: 0.5rem;
		height: 0.5rem;
		border: 1.5px solid var(--control-line);
		border-radius: 50%;
	}
	.state.on i {
		border-color: var(--accent);
		background: var(--accent);
	}
	.state.unknown i {
		border-style: dashed;
		border-radius: 0;
	}
	.readings {
		display: flex;
		flex-wrap: wrap;
		gap: 0.125rem 0.625rem;
		margin-left: auto;
		white-space: nowrap;
	}
	.readings .hold {
		color: var(--warn);
		font-weight: 600;
	}
	.readings .stop {
		color: var(--danger);
		font-weight: 600;
	}
	.note {
		flex-basis: 100%;
		color: var(--muted);
	}
	.blocked {
		color: var(--warn);
	}
	@media (width >= 56rem) {
		.legend {
			display: inline-flex;
			align-items: center;
			gap: 0.375rem;
		}
		.legend i {
			width: 1.25rem;
			height: 0.75rem;
			border: 1px solid var(--accent);
			border-radius: 0.25rem;
			background: var(--accent-soft);
		}
		.legend .waiting {
			margin-left: 0.5rem;
			border: 1px dashed var(--control-line);
			background: none;
		}
		.chart {
			--label: 16.5rem;
			overflow: clip;
		}
		.axis {
			display: block;
			position: relative;
			height: 1.5rem;
			margin-left: var(--label);
		}
		.axis span {
			position: absolute;
			white-space: nowrap;
		}
		li {
			display: grid;
			grid-template-columns: var(--label) minmax(0, 1fr);
		}
		.machine {
			align-content: start;
			gap: 0.125rem 0.75rem;
			padding: 0.75rem 1.5rem 0.875rem 0;
		}
		.state {
			margin-left: auto;
		}
		.readings {
			flex-basis: 100%;
			gap: 0.75rem;
			margin: 0;
		}
		.heat {
			display: block;
			position: relative;
			flex-basis: 100%;
			height: 0.25rem;
			margin-block: 0.25rem;
			border-radius: 0.125rem;
			background: var(--fill-strong);
		}
		.heat b {
			display: block;
			height: 100%;
			border-radius: inherit;
			background: var(--accent);
		}
		.heat.hold b {
			background: var(--warn);
		}
		.heat.stop b {
			background: var(--danger);
		}
		.heat i {
			position: absolute;
			top: -0.1875rem;
			width: 1px;
			height: 0.625rem;
			background: var(--control-line);
		}
		.lane {
			display: grid;
			align-content: start;
			gap: 0.25rem;
			position: relative;
			padding-block: 0.75rem;
		}
		.line {
			position: absolute;
			inset-block: 0;
			width: 1px;
			background: var(--line);
		}
		.slot {
			position: relative;
			height: 1.75rem;
		}
		.bar {
			position: absolute;
			inset-block: 0;
			min-width: 0.375rem;
			border: 1px solid var(--accent);
			border-radius: 0.375rem;
			background: var(--accent-soft);
		}
		.bar.waiting {
			border: 1px dashed var(--control-line);
			background: var(--surface);
		}
		/* Nobody knows the end, so the bar fades out instead of ending. */
		.bar.endless {
			width: 100%;
			border-right: 0;
			border-radius: 0.375rem 0 0 0.375rem;
			mask: linear-gradient(to right, #000 25%, transparent 80%);
		}
		.label {
			position: absolute;
			padding-inline: 0.625rem;
			font-weight: 550;
			line-height: 1.75rem;
			white-space: nowrap;
		}
		.free {
			position: relative;
			justify-self: start;
			padding-inline: 0.625rem;
			line-height: 1.75rem;
		}
	}
</style>
