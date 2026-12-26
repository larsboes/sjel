<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import { Feed } from '#lib/queue/feed.svelte.js';
	import { machine, noLiveData } from '#lib/queue/view.js';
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
	import Trip from './Trip.svelte';
	import { formatAge, ZONE } from '#lib/overview-time.js';

	let { data } = $props();
	onMount(keepCopy);
	const TASKS = 5;
	const STATES = { ok: '', old: 'Old', missing: 'No data yet', unreadable: 'Not readable' };

	// The queue is in the first answer already, so the heading does not change after the page has opened.
	const feed = new Feed(untrack(() => data.queue));
	let visibility = $state<DocumentVisibilityState>();
	$effect(() => {
		if (visibility !== 'visible') return;
		const stop = feed.start();
		// Refresh the status report and task snapshot even if Home stays open all morning.
		const timer = setInterval(() => { if (navigator.onLine) void refreshAll().catch(() => {}); }, 120_000);
		return () => { clearInterval(timer); stop(); };
	});

	const machines = $derived(feed.queue?.nodes.map((node) => machine(node, feed.queue!.limits, feed.now)) ?? []);
	const now = $derived(feed.now * 1000 || data.now);
	const report = $derived(data.health?.report);
	const reported = $derived(!!report && report.at <= now + 60_000 && now - report.at < 5 * 60_000);
	const today = $derived(localTime(now, ZONE).date);
	const scan = $derived(data.data[0]!);
	const current = $derived(data.trips?.current);
	const needs = $derived(needsOf(data.security, feed.queue?.jobs ?? [], feed.now));
	const unknown = $derived(
		[
			!data.security && { name: 'Security', href: '/security', why: STATES[scan.state].toLowerCase() },
			!feed.queue && { name: 'Queue', href: '/queue', why: noLiveData(feed.now, feed.lastContact) },
			!data.trips && { name: 'Trips', href: '/trips', why: 'not readable' },
			data.trips?.newer && { name: 'Trips', href: '/trips', why: 'one needs a newer version of the app' }
		].filter((part) => !!part)
	);
	const verdict = $derived.by(() => {
		// Only complete and recent data can say that nothing is open.
		if (unknown.length || scan.state !== 'ok' || data.security?.gap || data.taskAge.state === 'old' || data.taskAge.state === 'unreadable') return 'Not everything is known';
		return 'Nothing needs you';
	});
	/** Everything that is older than it should be, in one line. */
	const old = $derived(
		[...data.data, data.taskAge].filter(({ state }) => state === 'old')
	);
	let sources: HTMLDetailsElement;
	const agenda = new Agenda();
	$effect(() => {
		if (visibility !== 'visible') return;
		const start = today;
		return untrack(() => agenda.watch(start, 7));
	});
	const events = $derived((agenda.schedule?.days ?? []).flatMap((day) => agenda.events(day)));
	const first = $derived(moments(current?.today?.next, events, now)[0]);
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
	const fresh = $derived(data.data.every(({ state }) => state === 'ok'));
</script>

<svelte:head><title>Home · Sjel</title></svelte:head>
<svelte:document bind:visibilityState={visibility} />

{#snippet taskRows(rows: NonNullable<typeof data.tasks>)}
	<ul class="rows" role="list">
		{#each rows as task (task.href)}
			<li class="opens">
				<a class="name" href={task.href}>{task.title}</a>
				<p class="facts">
					<span>{task.project}</span>
					{#if task.doing}<span>Doing</span>{/if}
					{#if task.due}<span class={{ state: task.overdue }}>{task.overdue ? 'Overdue · ' : ''}{task.due}</span>{/if}
				</p>
			</li>
		{/each}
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
	{#if old.length}
		<p class="small state">Old data: {old[0]!.label}{old.length > 1 ? ` and ${old.length - 1} more` : ''}, {old[0]!.age}. <a href="#data" onclick={() => (sources.open = true)}>Show the sources</a></p>
	{/if}
	{#if data.security?.gap}<p class="notice">{data.security.gap}</p>{/if}
</header>

<div class="areas">
	<div class="now"><Now {first} trip={current ?? null} {agenda} {now} /></div>

	{#if needs.length}
		<div class="needs"><Needs {needs} now={feed.now} refresh={() => feed.refresh()} /></div>
	{:else}
		<section class="panel needs">
			<h2>{verdict}</h2>
			<p class="muted">{verdict === 'Nothing needs you' ? 'The security scan and the queue are clear.' : 'Nothing is open in the data that arrived.'}</p>
		</section>
	{/if}

	<section class="panel day"><Day {agenda} trip={current ?? null} {today} {now} lead={first?.kind === 'event' ? first.event : undefined} /></section>

	<section class="panel tasks">
		<div class="head">
			<h2>Project tasks</h2>
			{#if data.tasks}<span class="muted small">{data.taskAge.age}</span>{/if}
		</div>
		{#if data.tasks?.length}
			{@render taskRows(data.tasks.slice(0, TASKS))}
			{#if data.tasks.length > TASKS}
				<details>
					<summary>Show {data.tasks.length - TASKS} more</summary>
					{@render taskRows(data.tasks.slice(TASKS))}
				</details>
			{/if}
		{:else}
			<p class="muted">{data.tasks ? 'No open tasks in this snapshot.' : `${STATES[data.taskAge.state] || 'Not known'}.`}</p>
		{/if}
	</section>
	<section class="panel trip"><Trip trip={current ?? null} readable={!!data.trips} {now} /></section>

	{#if machines.length || data.health}
		<section class="panel machines">
			<h2><a href="/queue">Machines</a></h2>
			<ul class="rows" role="list">
				{#each machines as node (node.name)}
					<li>
						<div class="line">
							<span class="name">{node.name}</span>
							{#if node.figures?.temperature != null}
								<span class={['number', node.figures.heat === 'normal' ? 'muted' : 'state']}>{node.figures.temperature} °C</span>
							{/if}
						</div>
						<p class="facts">
							<span>{node.stateText}</span>
							{#if node.blocked}<span>{node.blocked}</span>{/if}
							{#each node.notes as note}<span>{note}</span>{/each}
						</p>
					</li>
				{/each}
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
						{const late = $derived(stamp !== null && now - stamp > days * 86400000)}
						<li class="line">
							<span>{label}</span>
							<span class={['small', late || !known ? 'state' : 'muted']}>{late ? 'Old · ' : ''}{known && stamp !== null ? formatAge(stamp, now) : 'Unknown'}</span>
						</li>
					{/each}
				{/if}
			</ul>
		</section>
	{/if}
</div>

<footer>
	{#if updates}<p class="muted small">{updates} <a href="/security#projects">Show the updates</a></p>{/if}
	<details id="data" bind:this={sources}>
		<summary class="muted small">{fresh ? 'Data from the Mac is up to date' : 'Data from the Mac'}</summary>
		<ul class="rows" role="list">
			{#each [...data.data, data.taskAge] as source (source.name)}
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
	}
</style>
