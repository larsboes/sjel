<script lang="ts">
	import { onMount, tick } from 'svelte';
	import { refreshAll } from '$app/navigation';
	import type { Failure } from '#lib/server/journeys/rail.js';
	import type { Option, Result } from '#lib/server/journeys/view.js';
	import { counted } from '#lib/ui/text.js';
	import {
		ago,
		berlin,
		duration,
		euro,
		forget,
		lastResult,
		recentTrips,
		remember,
		type Last,
		type Place,
		type Search,
		type Trip
	} from './device.js';
	import Price from './Price.svelte';
	import Route from './Route.svelte';
	import StationInput from './StationInput.svelte';
	import Trains from './Trains.svelte';

	let { data } = $props();

	let from = $state.raw<Place>({ name: '' });
	let to = $state.raw<Place>({ name: '' });
	let mode = $state<Search['mode']>('arrive_by');
	let at = $state('');
	let maxEur = $state<number | null>(null);
	let direct = $state(false);

	let editing = $state(true);
	let searching = $state(false);
	let errors = $state<{ from?: string; to?: string; at?: string; page?: string }>({});
	let last = $state.raw<Last>();
	let recent = $state.raw<Trip[]>([]);
	let now = $state(0);
	let otherZone = $state(false);
	let form = $state<HTMLFormElement>();
	let heading = $state<HTMLElement>();

	/** After this the page says at the top that the result is old. */
	const OLD_MS = 15 * 60_000;
	const result = $derived(last?.result);
	const best = $derived(result?.recommended);
	const backup = $derived(result?.backup);
	const showForm = $derived(data.available && (editing || !last));

	onMount(() => {
		now = Date.now();
		at = `${berlin(now + 5 * 3600_000).slice(0, 13)}:00`;
		recent = recentTrips();
		last = lastResult();
		if (last) {
			({ from, to, mode, maxEur, direct } = last.search);
			if (last.search.at > berlin(now)) at = last.search.at;
			editing = false;
		}
		const minute = Math.floor(now / 60_000) * 60_000;
		otherZone = Date.parse(berlin(minute)) !== minute;
		const clock = setInterval(() => (now = Date.now()), 30_000);
		return () => clearInterval(clock);
	});

	function swap() {
		[from, to] = [to, from];
		errors = {};
	}
	async function edit() {
		editing = true;
		await tick();
		form?.querySelector('input')?.focus();
	}
	function useRecent(trip: Trip) {
		({ from, to } = trip);
		errors = {};
		form?.querySelector<HTMLElement>('#at')?.focus();
	}
	function clear() {
		forget();
		recent = [];
		last = undefined;
		editing = true;
	}

	const PAGE_ERRORS: Record<string, string> = {
		unavailable: 'Search is not available right now. The search service does not answer.',
		busy: 'Another search is still running. Try again in a few seconds.',
		timeout: 'The timetable took too long to answer. Try again.',
		provider: 'The timetable service had an error. Try again in a few minutes.',
		offline: 'No connection to Sjel. Check the network and Tailscale.'
	};
	const FIELD_ERRORS: Record<string, string> = {
		unknown_station: 'No station found with this name. Choose one from the list.',
		same_station: 'Choose another station than the start.',
		past: 'This time has passed.',
		too_far: 'The timetable does not reach this far.'
	};
	const FIELDS: Record<string, 'from' | 'to' | 'at'> = { from: 'from', to: 'to', arrive_by: 'at', when: 'at' };
	function explain({ error, field }: Failure): typeof errors {
		const name = FIELDS[field ?? ''];
		if (name) return { [name]: FIELD_ERRORS[error] ?? 'Check this field.' };
		return { page: PAGE_ERRORS[error] ?? 'The search did not work. Check the fields and try again.' };
	}

	async function ask(search: Search): Promise<Result | Failure> {
		const { from, to, mode, at, maxEur, direct } = search;
		try {
			const response = await fetch('/api/journeys', {
				method: 'POST',
				headers: { 'X-Sjel': '1', 'Content-Type': 'application/json' },
				body: JSON.stringify({
					from: from.name,
					from_id: from.id,
					to: to.name,
					to_id: to.id,
					[mode]: at,
					max_eur: maxEur ?? undefined,
					direct
				})
			});
			return (await response.json()) as Result | Failure;
		} catch {
			return { error: 'offline' };
		}
	}
	async function run(event: SubmitEvent) {
		event.preventDefault();
		if (searching) return;
		errors = {};
		searching = true;
		const search: Search = { from, to, mode, at, maxEur, direct };
		const answer = await ask(search);
		searching = false;
		now = Date.now();
		if ('error' in answer) {
			errors = explain(answer);
			await tick();
			form?.querySelector<HTMLElement>('[aria-invalid="true"]')?.focus();
			return;
		}
		// The answer has the full names of the stations.
		({ from, to } = answer);
		last = { search: { ...search, from, to }, result: answer };
		recent = remember(last);
		editing = false;
		await tick();
		heading?.focus();
	}

	const summary = $derived.by(() => {
		if (!last) return '';
		const { result, search } = last;
		const time = result.arriveBy ?? result.leaveAt;
		return [
			time && `${result.arriveBy ? 'Arrive by' : 'Leave at'} ${time.day}, ${time.clock}`,
			search.maxEur !== null && `up to ${euro(search.maxEur)}`,
			search.direct && 'direct only'
		]
			.filter(Boolean)
			.join(', ');
	});
	const extras = $derived(
		[maxEur !== null && `Up to ${euro(maxEur)}`, direct && 'Direct only'].filter(Boolean).join(', ') ||
			'Budget, direct only'
	);
	const changes = (option: Option) => (option.changes ? counted(option.changes, 'change') : 'Direct');
	const margin = (minutes: number) =>
		minutes ? `${duration(Math.abs(minutes))} ${minutes < 0 ? 'after' : 'before'} your deadline` : 'Exactly at your deadline';
	/** Without a price the page cannot promise that the site sells this journey. */
	const bookLabel = ({ price, book }: Option) => `${price === null ? 'Check price' : 'Book'} on ${book?.host}`;
	/** The same in few words, for the rows below. */
	const spare = (minutes: number) => (minutes ? `${duration(minutes)} to spare` : 'Nothing to spare');
	// One sentence instead of the same words in every row.
	const noPrices = $derived(!!result?.others.length && result.others.every((option) => option.price === null));
</script>

<svelte:head><title>Trains · Sjel</title></svelte:head>

<!-- The date of the recommended departure stands above it. Another date needs its own words. -->
{#snippet times(option: Option)}
	<span class="times number">
		{#if option.dep.day !== best?.dep.day}<span class="day">{option.dep.day}</span>{/if}
		<span class="clocks">
			{option.dep.clock}<span aria-hidden="true" class="arrow">→</span><span class="visually-hidden">{' to '}</span>{option.arr
				.clock}
		</span>
		{#if option.nights}<span class="next">{option.arr.day}</span>{/if}
	</span>
{/snippet}

{#snippet tickets(option: Option)}
	{#if option.issuers.length > 1}
		<p class="warn">
			Separate tickets: {option.issuers.join(' and ')}. A delay on one does not protect the other.
		</p>
	{:else if option.issuers[0] !== 'DB'}
		<p class="muted">This needs a {option.issuers[0]} ticket.</p>
	{/if}
{/snippet}

{#snippet chevron()}
	<svg class="icon chevron" viewBox="0 0 24 24" aria-hidden="true"><path d="m6 9 6 6 6-6" /></svg>
{/snippet}

<h1>Trains</h1>

{#if !data.available}
	<div class="notice" role="status">
		<p><strong>Search is not available.</strong> The search service does not answer.</p>
		<button type="button" class="button" onclick={() => refreshAll()}>Check again</button>
	</div>
{:else if showForm}
	<form class="panel" bind:this={form} onsubmit={run} aria-label="Search a journey">
		<div class="stations">
			<StationInput id="from" label="From" bind:place={from} bind:error={errors.from} />
			<button type="button" class="button icon swap" onclick={swap} aria-label="Swap start and destination">
				<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 4v15m0 0-4-4m4 4 4-4M16 20V5m0 0-4 4m4-4 4 4" /></svg>
			</button>
			<StationInput id="to" label="To" bind:place={to} bind:error={errors.to} />
		</div>
		<div class="when">
			<fieldset>
				<legend class="visually-hidden">What the time means</legend>
				<label><input type="radio" name="mode" value="arrive_by" bind:group={mode} /> Arrive by</label>
				<label><input type="radio" name="mode" value="when" bind:group={mode} /> Leave at</label>
			</fieldset>
			<div class="field">
				<label class="visually-hidden" for="at">Date and time</label>
				<input
					id="at"
					class="input number"
					type="datetime-local"
					required
					bind:value={at}
					oninput={() => (errors.at = undefined)}
					aria-invalid={errors.at ? 'true' : undefined}
					aria-describedby={errors.at ? 'at-error' : undefined}
				/>
				{#if errors.at}<p class="error small" id="at-error">{errors.at}</p>{/if}
				{#if otherZone}<p class="muted small">In German time</p>{/if}
			</div>
		</div>
		<details>
			<summary>{extras}{@render chevron()}</summary>
			<div class="extras">
				<div class="field">
					<label for="budget">Budget in euros</label>
					<input id="budget" class="input" type="number" inputmode="decimal" min="0" max="10000" step="any" bind:value={maxEur} />
				</div>
				<label class="check"><input type="checkbox" bind:checked={direct} /> Direct trains only</label>
			</div>
		</details>
		<button class="button primary go" disabled={searching}>{searching ? 'Searching…' : 'Search'}</button>
	</form>
{:else if last}
	<button type="button" class="line" onclick={edit}>
		<span>
			<span class="name">{last.result.from.name} → {last.result.to.name}</span>
			<span class="muted small">{summary}</span>
		</span>
		<span class="edit">Change</span>
	</button>
{/if}

{#if errors.page}<p class="notice" role="alert">{errors.page}</p>{/if}
<details class="manual">
	<summary>Add a train by hand{@render chevron()}</summary>
	{#if data.trips.length}
		<p class="muted small">Choose a trip, then enter the train in its shortlist. This does not confirm a booking.</p>
		<ul class="rows" role="list">
			{#each data.trips as trip (trip.id)}
				<li class="row opens"><a class="name" href="/trips/{encodeURIComponent(trip.id)}?view=ideas&kind=train#shortlist">{trip.title}</a><p class="small muted">{trip.when}</p></li>
			{/each}
		</ul>
	{:else}
		<p><a href="/trips">Create a trip or show Ideas in a trip</a> to save a train.</p>
	{/if}
</details>
<p class="visually-hidden" role="status">{searching ? 'Searching the timetable' : ''}</p>

{#if searching}
	<div class="loading" aria-hidden="true"><span></span><span></span><span></span></div>
{:else if last && result}
	{#if showForm || !data.available}
		<p class="muted">Last result: {result.from.name} → {result.to.name}. {summary}</p>
	{/if}
	{#if now - result.observed > OLD_MS}
		<p class="notice"><span><strong>Searched {ago(result.observed, now)}.</strong> Search again before you rely on it.</span></p>
	{/if}
	{#if best}
		<section class="panel block best">
			<div class="head">
				<h2 tabindex="-1" bind:this={heading}>Recommended</h2>
				<span class="muted number">{best.dep.day}</span>
			</div>
			<p class="big">{@render times(best)}</p>
			<p class="gist">
				<span class="muted">{duration(best.minutes)}, {changes(best).toLowerCase()}</span>
				{#if best.margin !== null}
					<span class={result.smallMargin === null ? 'margin' : 'warn'}>{margin(best.margin)}</span>
				{/if}
				{#if result.smallMargin !== null}
					<span class="warn">Small margin. No train found arrives {result.smallMargin} min early.</span>
				{/if}
				{#if best.leaves < now}<span class="warn">This train has left.</span>{/if}
				{#if best.short}<span class="warn">Very short change. A small delay can break it.</span>{/if}
			</p>
			<div class="route"><Route option={best} /></div>
			<div class="book">
				<p class="muted"><Price option={best} maxEur={result.maxEur} /></p>
				{@render tickets(best)}
				{#if best.book}
					<a class={['button', { primary: !showForm }]} href={best.book.href} target="_blank" rel="noreferrer">{bookLabel(best)}</a>
				{:else}
					<p class="muted">No booking link for this journey.</p>
				{/if}
			</div>
		</section>

		<section class="block">
			<h2>
				{backup && !backup.atStart
					? `If you miss the change in ${backup.from}`
					: best.changes
						? 'If you miss the first train'
						: 'If you miss this train'}
			</h2>
			{#if backup}
				<details class="option">
					<summary>
						{@render times(backup.option)}
						<Trains option={backup.option} />
						<span class="facts">
							<span>{duration(backup.option.minutes)}</span>
							{#if backup.option.margin !== null}
								<span class={{ warn: backup.option.margin < 0 }}>{margin(backup.option.margin)}</span>
							{/if}
						</span>
						{@render chevron()}
					</summary>
					<div class="route"><Route option={backup.option} /></div>
				</details>
				<p class="muted small">
					{#if best.issuers.join() === backup.option.issuers.join()}
						Check that your ticket is valid on this train.
					{:else}
						This needs another ticket: {backup.option.issuers.join(' and ')}.
					{/if}
				</p>
			{:else}
				<p class="muted">
					{result.backupChecked
						? 'The timetable shows no later connection.'
						: 'The search for a backup did not work. Search again to try it.'}
				</p>
			{/if}
		</section>

		{#if result.others.length}
			<section class="block">
				<h2>Other options</h2>
				{#if noPrices}<p class="muted small">No prices known for these trains{result.maxEur === null ? '' : `, so your ${euro(result.maxEur)} budget is not checked`}.</p>{/if}
				<ul class="rows" role="list">
					{#each result.others as option, index (index)}
						<li>
							<details class="option">
								<summary>
									{@render times(option)}
									<Trains {option} />
									<span class="facts">
										<span>{duration(option.minutes)}</span>
										{#if option.margin !== null}<span>{spare(option.margin)}</span>{/if}
										{#if option.issuers.length > 1}
											<span class="warn">Separate tickets</span>
										{:else if option.issuers[0] !== 'DB'}
											<span>{option.issuers[0]}</span>
										{/if}
										{#if !noPrices}<Price {option} maxEur={result.maxEur} />{/if}
									</span>
									{@render chevron()}
								</summary>
								<div class="route"><Route {option} /></div>
								<div class="book">
									{@render tickets(option)}
									{#if option.book}
										<a class="button" href={option.book.href} target="_blank" rel="noreferrer">{bookLabel(option)}</a>
									{/if}
								</div>
							</details>
						</li>
					{/each}
				</ul>
			</section>
		{/if}
	{:else}
		<section class="block">
			<h2 tabindex="-1" bind:this={heading}>No journey found</h2>
			<p class="muted">
				{result.arriveBy ? 'The timetable shows no train that arrives in time.' : 'The timetable shows no train after this time.'}
				{last.search.direct ? 'Allow changes or choose another time.' : 'Choose another time.'}
			</p>
		</section>
	{/if}
	<footer class="muted small">
		<p>Searched {ago(result.observed, now)}. Trains and delays can change.</p>
		<p>
			Timetable: <a href="https://imtakt.dev/bildnachweise" target="_blank" rel="noreferrer">ImTakt, DELFI e.V. (CC BY 4.0)</a>
		</p>
	</footer>
{/if}

{#if recent.length && !searching && (showForm || !data.available)}
	<section class="block">
		<h2>Recent</h2>
		{#if data.available}
			<ul class="rows" role="list">
				{#each recent as trip (`${trip.from.id} ${trip.to.id}`)}
					<li>
						<button type="button" class="recent" onclick={() => useRecent(trip)}>{trip.from.name} → {trip.to.name}</button>
					</li>
				{/each}
			</ul>
		{/if}
		<p><button type="button" class="button quiet clear" onclick={clear}>Clear recent searches</button></p>
	</section>
{/if}

<style>
	form,
	.notice {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	.notice {
		justify-items: start;
		gap: 0.75rem;
	}
	.stations {
		display: grid;
		grid-template-columns: minmax(0, 1fr) var(--target);
		gap: 0.75rem 0.25rem;
	}
	.stations > :global(.field) {
		grid-column: 1;
	}
	.swap {
		grid-column: 2;
		grid-row: 1 / span 2;
		align-self: center;
	}
	.when {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	#at {
		height: 2.75rem;
	}
	fieldset {
		display: grid;
		grid-template-columns: 1fr 1fr;
		align-self: start;
		margin: 0;
		padding: 0.1875rem;
		border: 0;
		border-radius: var(--radius-small);
		background: var(--fill);
	}
	fieldset label {
		position: relative;
		display: grid;
		place-items: center;
		min-height: 2.375rem;
		padding: 0 0.75rem;
		border-radius: 0.375rem;
		color: var(--muted);
		font-size: 0.9375rem;
		font-weight: 550;
		cursor: pointer;
	}
	fieldset input {
		position: absolute;
		inset: -0.1875rem 0;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	fieldset label:has(:checked) {
		background: var(--surface);
		box-shadow: 0 1px 2px rgb(0 0 0 / 0.14);
		color: var(--text);
	}
	fieldset label:has(:focus-visible) {
		outline: 2px solid var(--accent);
		outline-offset: 2px;
	}
	/* An arrow at the end replaces the marker of the browser. */
	summary {
		list-style: none;
		cursor: pointer;
	}
	summary::-webkit-details-marker {
		display: none;
	}
	.manual summary,
	form summary {
		width: fit-content;
		display: flex;
		align-items: center;
		gap: 0.25rem;
		min-height: var(--target);
		color: var(--accent);
		font-size: 0.9375rem;
		font-weight: 550;
	}
	.extras {
		display: flex;
		flex-wrap: wrap;
		align-items: end;
		gap: 0.5rem 1.5rem;
	}
	.extras .field {
		width: 9rem;
	}
	.check {
		display: inline-flex;
		align-items: center;
		gap: 0.5rem;
		min-height: max(var(--target), 2.5rem);
		cursor: pointer;
	}
	.check input {
		width: 1.25rem;
		height: 1.25rem;
		margin: 0;
		accent-color: var(--accent);
	}
	.error {
		color: var(--danger);
	}
	.line {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		width: 100%;
		padding: 0.75rem 1rem;
		border: 0;
		border-radius: var(--radius);
		background: var(--card);
		box-shadow: var(--raise);
		text-align: start;
		cursor: pointer;
	}
	.line > :first-child {
		display: grid;
		min-width: 0;
	}
	.edit {
		color: var(--accent);
		font-size: 0.9375rem;
		font-weight: 550;
	}
	h2:focus {
		outline: none;
	}
	.arrow {
		margin-inline: 0.35em;
		color: var(--muted);
		font-weight: 400;
	}
	.big .times {
		font-size: 2rem;
		font-weight: 680;
		letter-spacing: -0.02em;
		line-height: 1.2;
	}
	.day,
	.next {
		color: var(--muted);
		font-size: 0.875rem;
		font-weight: 550;
		letter-spacing: 0;
		white-space: nowrap;
	}
	.times {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.5rem;
	}
	.clocks {
		white-space: nowrap;
	}
	.margin {
		color: var(--accent);
		font-weight: 550;
	}
	.option .times {
		font-weight: 600;
	}
	.option summary {
		display: grid;
		grid-template-columns: minmax(0, 1fr) auto;
		align-items: center;
		column-gap: 1rem;
		min-height: var(--target);
	}
	.option summary > :global(:not(svg)) {
		grid-column: 1;
	}
	.option .chevron {
		grid-area: 1 / 2 / span 3;
	}
	.chevron {
		color: var(--muted);
		transition: rotate var(--quick);
	}
	[open] > summary > .chevron {
		rotate: 180deg;
	}
	.route {
		padding-block: 0.75rem;
	}
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: baseline;
		gap: 0 0.75rem;
	}
	.gist > span {
		display: block;
	}
	.book {
		display: grid;
		align-content: start;
		justify-items: start;
		gap: 0.5rem;
	}
	.warn {
		color: var(--warn);
	}
	footer {
		display: grid;
		gap: 0.25rem;
	}
	.recent {
		width: 100%;
		min-height: var(--target);
		padding: 0;
		border: 0;
		background: none;
		text-align: start;
		cursor: pointer;
	}
	.clear {
		margin-inline-start: -0.875rem;
	}
	.loading {
		display: grid;
		gap: 0.75rem;
	}
	.loading span {
		height: 1.25rem;
		border-radius: var(--radius-small);
		background: var(--fill-strong);
		animation: wait 1.2s ease-in-out infinite alternate;
	}
	.loading span:first-child {
		width: 60%;
		height: 2.5rem;
	}
	.loading span:last-child {
		width: 80%;
	}
	@keyframes wait {
		to {
			opacity: 0.45;
		}
	}
	@media (width >= 44rem) {
		.stations {
			grid-template-columns: minmax(0, 1fr) var(--target) minmax(0, 1fr);
		}
		.stations > :global(.field) {
			grid-column: auto;
			grid-row: 1;
		}
		.swap {
			grid-row: 1;
			align-self: start;
			margin-top: 1.625rem;
		}
		.when {
			grid-template-columns: 14rem 15rem;
		}
		/* The way beside its main facts, so the booking link stays in view. */
		.best {
			grid-template-columns: minmax(0, 1fr) minmax(0, 1fr);
			grid-template-rows: auto auto auto 1fr;
			column-gap: 2rem;
		}
		.best > * {
			grid-column: 1;
		}
		.best > .route {
			grid-area: 2 / 2 / span 3;
		}
		.go {
			justify-self: start;
			min-width: 9rem;
		}
	}
</style>
