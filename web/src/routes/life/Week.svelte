<script lang="ts">
	import { untrack } from 'svelte';
	import { formatDay } from '#lib/finance-format.js';
	import { capacity } from '#lib/life/capacity.js';
	import { monthName } from '#lib/life/scenario.js';
	import { formatTime } from '#lib/overview-time.js';
	import { send } from '#lib/records/send.js';
	import type { Commitments } from '#lib/server/life/commitments.js';
	import type { week } from '#lib/server/life/week.js';
	import { formatDuration, shortDay } from '#lib/trips/time.js';
	import { Agenda } from '../calendar/agenda.svelte.js';

	type Review = ReturnType<typeof week>;
	let open = $state(false);
	let busy = $state(false);
	let problem = $state('');
	let review = $state.raw<Review>();
	let plan = $state.raw<Commitments>();
	const agenda = new Agenda();
	const time = (minutes: number) => formatDuration(minutes * 60_000);
	const next = $derived(plan?.deadlines.filter((d) => d.due && d.due <= plan!.through) ?? []);
	const later = $derived(plan?.deadlines.filter((d) => !d.due || d.due > plan!.through) ?? []);
	const overdue = $derived(next.filter((d) => d.due! < plan!.today));
	const days = $derived(plan && !agenda.busy && !agenda.oldFrom ? capacity(agenda.schedule, plan.today, agenda.checked, next) : null);
	const firstGap = $derived(days?.find((d) => d.short > 0));
	const total = $derived(days?.at(-1));

	async function refresh() {
		if (busy) return;
		busy = true;
		problem = '';
		try {
			const response = await fetch('/api/life/week', { cache: 'no-store' });
			if (!response.ok) throw new Error();
			const data: { review: Review; plan: Commitments } = await response.json();
			review = data.review;
			plan = data.plan;
		} catch {
			review = undefined;
			plan = undefined;
			problem = 'The review could not load. Check the connection and refresh.';
		} finally { busy = false; }
	}
	$effect(() => {
		if (open) void untrack(refresh);
	});
	$effect(() => {
		const today = plan?.today;
		if (open && today) return untrack(() => agenda.watch(today, 7, true));
	});
	async function mark(undo: boolean) {
		if (!review || busy) return;
		busy = true;
		const result = await send<Review>('POST', '/api/life/week', { revision: review.revision, undo });
		busy = false;
		if ('problem' in result) problem = result.problem;
		else { review = result.done; problem = ''; }
	}
</script>

{#snippet deadlines(items: Commitments['deadlines'])}
	<ul class="rows" role="list">
		{#each items as item, i (i)}
			<li>
				<a href={item.url}>{item.title}</a>
				<p class="small">{item.due ? formatDay(item.due) : 'Set a delivery date'} · {item.minutes ? time(item.minutes) : 'Time unknown'}</p>
				{#if item.projectURL}<a href={item.projectURL}>{item.project}</a>{:else}{item.project}{/if}
				{#if item.goal}<a href={item.goal.href}>Goal · {item.goal.name}</a>{/if}
				{#each item.deliveries as film (film.href)}<a href={film.href}>Film · {film.title}</a>{/each}
			</li>
		{/each}
	</ul>
{/snippet}

<details class="panel week" bind:open>
	<summary>Weekly review <span class="small muted">Changes and commitments</span></summary>
	{#if open}
		<div class="block">
			<button class="button quiet refresh" type="button" disabled={busy} onclick={refresh}>{busy ? 'Updating…' : 'Refresh review'}</button>
			{#if problem}<p role="alert">{problem}</p>{/if}
			{#if review && plan}
				<details open={review.entries.length <= 6}>
					<summary>{review.first ? 'Last seven days' : 'Since your review'} · {review.entries.length} changed</summary>
					<p class="small muted">From {formatTime(Date.parse(review.since))} · Goal, task and trip plan edits</p>
					<ul class="rows" role="list">
						{#each review.entries as e, i (i)}
							<li>
								<span class="small muted">{e.kind} · {formatTime(Date.parse(e.at))}{e.edits > 1 ? ' · ' + e.edits + ' edits' : ''}</span>
								{#if e.href}<a href={e.href}>{e.title}</a>{:else}<b>{e.title}</b>{/if}
								<p>{e.detail}</p>
							</li>
						{:else}<li>No new edits in this period.</li>{/each}
					</ul>
					<div class="buttons">
						{#if review.entries.length || review.first}
							<button class="button" type="button" disabled={busy || !!problem} onclick={() => mark(false)}>Mark reviewed</button>
						{/if}
						{#if review.canUndo}<button class="button quiet" type="button" disabled={busy || !!problem} onclick={() => mark(true)}>Undo review</button>{/if}
					</div>
				</details>
				<section>
					<h2>Next seven days</h2>
					<p>{overdue.length} overdue · {next.length - overdue.length} due through {shortDay(plan.through)}</p>
					{#if total && days}
						<p class="number">{time(total.planned)} estimated · {time(total.available)} free</p>
						{#if firstGap}<p><b>{time(firstGap.short)} short by {shortDay(firstGap.date)}</b></p>{/if}
						{#if total.missing}<p>Missing estimates for {total.missing} tasks. Add minutes on each task.</p>{/if}
						<details>
							<summary>Time by deadline</summary>
							<p class="small">Cumulative through each day, including overdue work. Free time counts gaps of 30 minutes or more from 08:00 to 21:00 Berlin time. Timed events on all calendars include a ten-minute buffer. All-day events leave time open.</p>
							{#each days as d (d.date)}
								<p>{shortDay(d.date)} · {time(d.planned)} due · {time(d.available)} free {d.short ? ' · ' + time(d.short) + ' short' : ''}</p>
							{/each}
						</details>
					{:else}<p class="muted">{agenda.message || 'Free time needs seven current days from all calendars.'}</p>{/if}
					<a href="/calendar">Open calendar</a>
					{@render deadlines(next)}
					{#if later.length}
						<details><summary>Later deadlines and undated film tasks ({later.length})</summary>{@render deadlines(later)}</details>
					{/if}
					{#each plan.attention as g (g.href)}
						<p><a href={g.href}>{g.name}</a> · {g.reason}{g.deadline ? ' · ' + formatDay(g.deadline) : ''}</p>
					{/each}
					{#if plan.funding}
						<p>Latest saved plan · {formatTime(Date.parse(plan.funding.saved))} · {plan.funding.gap === null ? 'No projected gap' : 'First projected gap in ' + monthName(plan.funding.gap)}</p>
					{/if}
					<a href="/finance/investments#funding">Review funding scenarios</a>
				</section>
				<details>
					<summary>Projects with security findings ({plan.sources.some((s) => s.name === 'stack' && s.state !== 'ok') ? 'check source' : plan.affected.length})</summary>
					{#if plan.gap}<p>{plan.gap}</p>{/if}
					{#each plan.affected as project (project.name)}
						<h3><a href={project.href}>{project.name}</a> · {project.count}</h3>
						{#if project.due}<p>Next task due {formatDay(project.due)}</p>{/if}
						{#each project.issues as issue, i (i)}
							<p class="small">{issue.name} {issue.version} · {issue.vuln} · {issue.severity}{issue.urgent ? ' · urgent' : ''}</p>
						{/each}
						{#if project.count > project.issues.length}<p>Some findings lack package details.</p>{/if}
					{/each}
					<a href="/security">Review security findings</a>
				</details>
				<p class="small muted">Project and task snapshots · {plan.sources.map((s) => s.label + ' ' + s.state + (s.at ? ' · ' + formatTime(s.at) : '')).join(' · ')}</p>
				<p class="small muted">Film index · {plan.filmDate ? formatDay(plan.filmDate.slice(0, 10)) : 'unavailable'}. Link a task to a film in <a href="/explore">Explore</a> to track delivery.</p>
			{/if}
		</div>
	{/if}
</details>

<style>
	.week { overflow-wrap: anywhere; }
	summary { font-weight: 600; cursor: pointer; padding-block: 0.875rem; }
	.refresh { justify-self: start; }
	.week > summary { padding-block: 0.25rem; }
	summary span { font-weight: 400; margin-inline-start: 0.5rem; }
	li, section { display: grid; gap: 0.45rem; }
	section { gap: 0.75rem; border-block-start: 1px solid var(--line); padding-block-start: 1rem; }
	.buttons { display: flex; gap: 0.75rem; flex-wrap: wrap; }
</style>
