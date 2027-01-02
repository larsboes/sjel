<script lang="ts">
	import BackupDays from './BackupDays.svelte';
	import { onMount, untrack } from 'svelte';
	import Picture from '#lib/life/Picture.svelte';
	import { refreshAll } from '$app/navigation';
	import { LIFE_COPY } from '#lib/life/offline.js';
	import { keepCopy } from '#lib/trips/ui/offline.js';
	import { counted } from '#lib/ui/text.js';
	import Needs from './Needs.svelte';
	import { needsOf } from './needs.js';
	import { localTime, longDay } from '#lib/trips/time.js';
	import { Agenda } from './calendar/agenda.svelte.js';
	import Day from './Day.svelte';
	import { restOfDay } from './day.js';
	import { moments } from './moment.js';
	import Now from './Now.svelte';
	import ChangeTasks from '#lib/tasks/ChangeTasks.svelte';
	import Notice from '#lib/life/Notice.svelte';
	import { Saved } from '#lib/life/saved.svelte.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import TaskRows from '#lib/tasks/TaskRows.svelte';
	import Trip from './Trip.svelte';
	import { formatAge, ZONE } from '#lib/overview-time.js';

	let { data } = $props();
	onMount(() => {
		keepCopy();
		keepCopy(LIFE_COPY);
	});
	const TASKS = 5;
	const saved = new Saved();
	let changing = $state.raw<TaskRow[]>([]);
	const projects = $derived([...new Set(data.tasks?.map(({ project }) => project).filter(Boolean))].sort((a, b) => a.localeCompare(b, 'en')));
	const STATES = { ok: '', old: 'Old', missing: 'No data yet', unreadable: 'Not readable' };

	// The clocks of the device and the server can differ, so the time since the answer counts on from the server's time.
	const answered = $derived.by(() => {
		void data.now;
		return Date.now();
	});
	let clock = $state(0);
	const now = $derived(data.now + Math.max(0, clock - answered));
	let visibility = $state<DocumentVisibilityState>();
	$effect(() => {
		if (visibility !== 'visible') return;
		clock = Date.now();
		const tick = setInterval(() => (clock = Date.now()), 1000);
		// Refresh the status report and task snapshot even if Home stays open all morning.
		const timer = setInterval(() => { if (navigator.onLine) void refreshAll().catch(() => {}); }, 120_000);
		return () => { clearInterval(timer); clearInterval(tick); };
	});

	const report = $derived(data.health?.report);
	const reported = $derived(!!report && report.at <= now + 60_000 && now - report.at < 5 * 60_000);
	const today = $derived(localTime(now, ZONE).date);
	const scan = $derived(data.data[0]!);
	const current = $derived(data.trips?.current);
	const needs = $derived(needsOf(data.security, data.nightly));
	const unknown = $derived(
		[
			!data.security && { name: 'Security', href: '/security', why: STATES[scan.state].toLowerCase() },
			!data.trips && { name: 'Trips', href: '/trips', why: 'not readable' },
			data.trips?.newer && { name: 'Trips', href: '/trips', why: 'one needs a newer version of the app' }
		].filter((part) => !!part)
	);
	const verdict = $derived.by(() => {
		// Only complete and recent data can say that nothing is open.
		if (unknown.length || data.nightly?.age.state === 'old' || scan.state !== 'ok' || data.security?.gap || data.taskAge.state === 'old' || data.taskAge.state === 'unreadable') return 'Not everything is known';
		return 'Nothing needs you';
	});
	/** Everything that is older than it should be, in one line. */
	const readings = $derived([...data.data, data.taskAge, ...(data.nightly ? [data.nightly.age] : [])]);
	const old = $derived(readings.filter(({ state }) => state === 'old'));
	const lateBackup = (stamp: number | null, days: number) => stamp === null || stamp > now || now - stamp > days * 86_400_000;
	/** Machines that are fine wait in one line at the end. Anything failed, old or unknown shows them. */
	const trouble = $derived(
		(!!data.nightly && (data.nightly.failed.length > 0 || data.nightly.age.state !== 'ok')) ||
			(!!data.health && (!reported || !!report?.failures || report!.services.some(({ state }) => state !== 'active') || data.health.backups.some(({ stamp, days }) => lateBackup(stamp, days))))
	);
	const shownTasks = $derived(data.tasks?.slice(0, TASKS) ?? []);
	/** The step of a goal is a task too, so it never shows twice. */
	const goal = $derived(data.goal && !shownTasks.some(({ href }) => href === data.goal!.step.href) ? data.goal : null);
	const agenda = new Agenda();
	$effect(() => {
		if (visibility !== 'visible') return;
		const start = today;
		return untrack(() => agenda.watch(start, 7));
	});
	const events = $derived((agenda.schedule?.days ?? []).flatMap((day) => agenda.events(day)));
	const first = $derived(moments(current?.today?.next, events, now)[0]);
	/** A page has one large picture: on what comes next when that is a stop of the trip, else on the trip. */
	const leads = $derived(first?.kind === 'stop');
	/** Only a complete calendar can say when the day is free. */
	const rest = $derived.by(() => {
		const day = agenda.schedule?.days.find(({ date }) => date === today);
		return day && !agenda.missing.length && !agenda.oldFrom && (agenda.selected.length || !agenda.calendars.length) ? restOfDay(agenda.events(day), now) : '';
	});
	const updates = $derived.by(() => {
		const { automatic = 0, waiting = 0 } = data.security ?? {};
		return [
			automatic && `${counted(automatic, 'security update')} ${automatic === 1 ? 'installs' : 'install'} without you.`,
			waiting && `${waiting} waiting for upstream.`
		]
			.filter(Boolean)
			.join(' ');
	});
	const fresh = $derived(readings.every(({ state }) => state === 'ok'));
</script>

<svelte:head><title>Home · Sjel</title></svelte:head>
<svelte:document bind:visibilityState={visibility} />

{#snippet machines()}
	<ul class="rows" role="list">
		{#if report?.machine && reported}
			{const { name, temperature, load, memory } = $derived(report.machine)}
			<li>
				<span class="name">{name}</span>
				<p class="facts number">
					{#if temperature !== null}<span>{Math.round(temperature)} °C</span>{/if}
					{#if load !== null}<span>Load {load.toFixed(1)}</span>{/if}
					{#if memory}<span>{(memory.used / 1024).toFixed(1)} of {(memory.total / 1024).toFixed(1)} GB memory</span>{/if}
				</p>
			</li>
		{/if}
		{#if data.nightly}
			{const { failed, age } = $derived(data.nightly)}
			<li id="nightly">
				<div class="line"><span class="name">Nightly checks</span><span class="muted small">{age.age}</span></div>
				{#if age.state === 'old'}<p class="state">Out of date</p>{/if}
				{#if failed.length}
					<p class="state">Failed · {failed.join(', ')}</p>
					<p class="small">Run <code>shell/gate-log</code> on the Mac for the history.</p>
				{:else if age.state === 'ok'}<p class="muted small">All passed</p>{/if}
			</li>
		{/if}
		{#if data.health}
			{#if report && reported}
				{const down = $derived(report.services.filter(({ state }) => state !== 'active'))}
				{#if report.failures}<li class="line"><span>{counted(report.failures, 'failed unit')}</span><span class="muted small">{formatAge(report.at, now)}</span></li>{/if}
				{#each down as service (service.name)}
					<li class="line"><span>{service.name}</span><span class="state">{service.state}</span></li>
				{/each}
				{#if report.services.length > down.length}
					<li>
						<details>
							<summary>{counted(report.services.length - down.length, 'service')} active</summary>
							<p class="muted small">{report.services.filter((s) => !down.includes(s)).map(({ name }) => name).join(', ')}</p>
						</details>
					</li>
				{/if}
			{:else}
				<li class="state">Service status {report ? 'out of date' : 'unavailable'}</li>
			{/if}
			{#each data.health.backups as { label, stamp, days }}
				{const known = $derived(stamp !== null && stamp <= now)}
				{const late = $derived(known && lateBackup(stamp, days))}
				<li class="line">
					<span>{label}</span>
					<span class={['small', late || !known ? 'state' : 'muted']}>{late ? 'Old · ' : ''}{known && stamp !== null ? formatAge(stamp, now) : 'Unknown'}</span>
				</li>
			{/each}
		{/if}
		{#if data.backups.length}<li><BackupDays rows={data.backups} {now} /></li>{/if}
	</ul>
{/snippet}

<header data-wide>
	<h1>{longDay(today)}</h1>
	<p class="rest">{rest}</p>
	{#if unknown.length}
		<p class="muted small number">
			Not known now:
			{#each unknown as { name, href, why }, i (name + why)}{i ? '; ' : ''}<a {href}>{name}</a>, {why}{/each}.
		</p>
	{/if}
	{#if data.security?.gap}<p class="notice">{data.security.gap}</p>{/if}
</header>

<div class="areas">
	<div class="now"><Now {first} trip={current ?? null} {agenda} {now} /></div>

	{#if needs.length}
		<div class="needs"><Needs {needs} /></div>
	{:else}
		<section class="panel needs">
			<h2>{verdict}</h2>
			<p class="muted">{verdict === 'Nothing needs you' ? 'The security scan is clear.' : 'Nothing is open in the data that arrived.'}</p>
		</section>
	{/if}

	<section class="panel day"><Day {agenda} trip={current ?? null} {today} {now} lead={first?.kind === 'event' ? first.event : undefined} /></section>

	<section class="panel tasks">
		<div class="head">
			<h2><a href="/tasks">Tasks</a></h2>
			{#if data.tasks}<span class="muted small">{data.taskAge.age}</span>{/if}
		</div>
		<TaskRows
			tasks={shownTasks}
			rest={data.tasks?.slice(TASKS)}
			{saved}
			onchange={(task) => (changing = [task])}
			empty={data.tasks ? 'No open tasks.' : `${STATES[data.taskAge.state] || 'Not known'}.`}
		/>
		<Notice {saved} />
		{#if goal}
			<a class="goal" href="/life/goals/{encodeURIComponent(goal.id)}">
				<span class="thumb"><Picture id={goal.picture} /></span>
				<span><b>{goal.step.name}</b><span class="muted small">{goal.name}</span></span>
			</a>
		{/if}
	</section>
	<section class="panel trip"><Trip trip={current ?? null} readable={!!data.trips} {now} pictured={!leads} /></section>

	{#if trouble}<section class="panel machines"><h2>Machines</h2>{@render machines()}</section>{/if}
</div>

<footer>
	{#if updates}<p class="muted small">{updates} <a href="/security#projects">Show the updates</a></p>{/if}
	{#if (data.health || data.nightly || data.backups.length) && !trouble}
		<details>
			<summary class="muted small">Machines and checks are fine</summary>
			{@render machines()}
		</details>
	{/if}
	<details>
		<summary class={['small', old.length ? 'state' : 'muted']}>
			{#if old.length}Old data: {old[0]!.label}{old.length > 1 ? ` and ${old.length - 1} more` : ''}, {old[0]!.age}{:else}{fresh ? 'Data from the Mac is up to date' : 'Data from the Mac'}{/if}
		</summary>
		<ul class="rows" role="list">
			{#each readings as source (source.name)}
				<li class="row">
					<span>{source.label}</span>
					<span class="facts">
						{#if STATES[source.state]}<span class="state">{STATES[source.state]}</span>{/if}
						{#if source.age}<span>{source.age}{source.time && `, ${source.time}`}</span>{/if}
					</span>
				</li>
			{/each}
		</ul>
		<p class="muted small">Run <code>web/push-snapshots</code> on the Mac to send new data.</p>
	</details>
</footer>

{#if changing.length}<ChangeTasks tasks={changing} {projects} {saved} onclose={() => (changing = [])} />{/if}

<style>
	header,
	footer {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.25rem;
	}
	/* The place of the sentence stays free until the calendar has answered. */
	.rest {
		min-height: 1lh;
		color: var(--muted);
	}
	/* Room for a finger that does not move the lines. */
	p > a {
		padding-block: 0.875rem;
	}
	/* On the phone, one column: what needs the owner comes right after what happens now. */
	.areas {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	.areas > * {
		min-width: 0;
	}
	.needs > :global(.panel) {
		height: 100%;
	}
	.panel {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 0.5rem;
	}
	.panel > .rows:last-child {
		margin-bottom: calc(-1 * var(--inset));
	}
	.head,
	.line {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 1rem;
	}
	.goal {
		display: flex;
		align-items: center;
		gap: 0.875rem;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
		color: inherit;
		text-decoration: none;
	}
	.goal > span:last-child {
		display: grid;
		min-width: 0;
		overflow-wrap: anywhere;
	}
	.goal b {
		font-weight: 560;
	}
	.goal:hover b {
		color: var(--accent);
	}
	.thumb {
		position: relative;
		flex: none;
		width: 2.875rem;
		height: 2.875rem;
		border-radius: 0.875rem;
	}
	h2 a {
		color: inherit;
		text-decoration: none;
	}
	h2 a:hover {
		color: var(--accent);
	}
	summary {
		width: fit-content;
		cursor: pointer;
	}
	summary,
	footer p {
		padding-block: 0.75rem;
	}
	li summary {
		line-height: inherit;
	}
	footer .rows {
		max-width: 40rem;
	}
	.state {
		color: var(--warn);
		font-weight: 550;
	}

	/* Each area has a fixed place. Areas beside each other end together, so a quiet day has no holes. */
	@media (width >= 56rem) {
		.areas {
			grid-template: 'now now' auto 'day day' auto 'needs trip' auto 'tasks machines' auto / minmax(0, 1fr) minmax(0, 1fr);
		}
		.now {
			grid-area: now;
		}
		.day {
			grid-area: day;
		}
		.needs {
			grid-area: needs;
		}
		.tasks {
			grid-area: tasks;
		}
		.trip {
			grid-area: trip;
		}
		.machines {
			grid-area: machines;
		}
		.areas:not(:has(> .machines)) .tasks {
			grid-column: 1 / -1;
		}
	}
	@media (width >= 80rem) {
		.areas {
			grid-template: 'now now needs' auto 'day day needs' auto 'day day trip' 1fr 'tasks tasks machines' auto / minmax(0, 1fr) minmax(0, 1fr) minmax(0, 1fr);
			gap: 1.25rem;
		}
		.trip {
			align-self: start;
		}
	}
</style>
