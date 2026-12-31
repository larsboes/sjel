<script lang="ts">
	import { formatDay } from '#lib/finance-format.js';
	import { formatAge } from '#lib/overview-time.js';
	import type { BackupRow } from '#lib/server/overview/backups.js';

	let { rows, now }: { rows: BackupRow[]; now: number } = $props();

	const LABELS = { saved: 'saved', missed: 'missed', unknown: 'not known' };
	/** Without the year, because all days are in one month. */
	const short = (date: string) => formatDay(date).replace(/ \d{4}$/, '');
	/** Every value also stands in the text, so the marks need no table. */
	const summary = (row: BackupRow) => {
		const known = row.saved + row.missed.length;
		return known ? `${row.saved} of ${known} days` : 'Not known';
	};
</script>

<section aria-labelledby="backup-days">
	<h3 id="backup-days">Backups in 30 days</h3>
	{#each rows as row (row.name)}
		{const width = $derived(100 / row.days.length)}
		<div>
			<p class="line"><span>{row.name}</span><span class="muted small number">{summary(row)}{row.last ? ` · ${formatAge(row.last, now)}` : ''}</span></p>
			<svg aria-hidden="true">
				{#each row.days as { date, state }, i (date)}
					<svg x="{i * width}%" width="{width}%">
						<title>{formatDay(date)}: {LABELS[state]}</title>
						<rect class="hit" width="100%" height="100%" />
						<rect class={state} x="8%" width="84%" y={state === 'saved' ? '0' : '35%'} height={state === 'saved' ? '100%' : '30%'} rx="2" />
					</svg>
				{/each}
			</svg>
			{#if row.missed.length}<p class="missed small">Missed: {row.missed.slice(-4).map(short).join(', ')}{row.missed.length > 4 ? ` and ${row.missed.length - 4} more` : ''}</p>{/if}
		</div>
	{/each}
	<p class="ends muted"><span>{short(rows[0]!.days[0]!.date)}</span><span>Today</span></p>
</section>

<style>
	section,
	div {
		display: grid;
		gap: 0.375rem;
	}
	section {
		gap: 0.75rem;
	}
	h3 {
		font-size: 1rem;
		font-weight: 560;
	}
	.line,
	.ends {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	.ends {
		margin-top: -0.5rem;
		font-size: 0.8125rem;
	}
	div > svg {
		width: 100%;
		height: 1.5rem;
	}
	.hit {
		fill: transparent;
	}
	/* Quiet, so that a missed day is what the eye finds. */
	.saved {
		fill: color-mix(in oklab, var(--accent) 45%, transparent);
	}
	.missed {
		fill: var(--warn);
		color: var(--warn);
		font-weight: 550;
	}
	.unknown {
		fill: var(--fill-strong);
	}
	@media (forced-colors: active) {
		.saved {
			fill: CanvasText;
		}
		.missed {
			fill: Mark;
		}
	}
</style>
