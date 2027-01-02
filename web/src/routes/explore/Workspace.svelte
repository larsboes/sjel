<script lang="ts">
	import { goto, refreshAll, replaceState } from '$app/navigation';
	import { untrack } from 'svelte';
	import type { PageData } from './$types.js';
	import { Links } from '#lib/explore/edits.svelte.js';
	import { keepChoice } from '#lib/explore/memory.js';
	import Notice from '#lib/explore/Notice.svelte';
	import GoalThread from '#lib/explore/GoalThread.svelte';
	import Impact from '#lib/explore/Impact.svelte';
	import Space from '#lib/explore/Space.svelte';
	import World from '#lib/explore/World.svelte';
	import Reach from '#lib/explore/Reach.svelte';
	import Inspector from '#lib/explore/map/Inspector.svelte';
	import { arrange, ARRANGEMENTS, ASIDE, sections, type Arrangement } from '#lib/explore/arrange.js';
	import { blastRadius } from '#lib/explore/impact.js';
	import { BETWEEN, isTool, isUser, reach as reachOf, survey } from '#lib/explore/reach.js';
	import { goalThread } from '#lib/explore/thread.js';
	import { mapHref } from '#lib/explore/map/view.js';
	import { located } from '#lib/explore/geo.js';
	import { EVERY_SOURCE, filtered, search as searchIn } from '#lib/explore/filter.js';
	import { categoryOf, pathBetween } from '#lib/explore/graph.js';
	import { journey } from '#lib/explore/journey.js';
	import { join, SCOPES, type Scope } from '#lib/explore/ontology.js';
	import { SOURCES, type Relation } from '#lib/explore/relations.js';
	import type { ExploreNode } from '#lib/explore/types.js';

	let { data }: { data: PageData } = $props();
	const records = new Links(() => data.dataset, {
		edits: () => (whole ?? data.technology).edits,
		refresh: async () => {
			await refreshAll();
			if (whole) await load();
		}
	});
	let scope = $state<Scope>(untrack(() => data.scope));
	const tools = $derived(scope === 'Technology');
	let by = $state<Arrangement>(untrack(() => data.by));
	/** What the control shows while the packages load. */
	let wanted = $state<Arrangement>(untrack(() => data.by));
	/** The inventory with every package. The page has it for the technology view, and loads it when somebody needs it. */
	let whole = $state.raw<PageData['technology'] | undefined>(untrack(() => (data.by === 'kind' ? undefined : data.technology)));
	/** The graph shows the packages without a finding too. */
	let every = $state(untrack(() => data.by !== 'kind'));
	const few = $derived(
		data.by === 'kind' ? data.technology : { ...data.technology, nodes: data.technology.nodes.filter((n) =>
			n.kind !== 'package' || n.findings || n.id === data.at || data.technology.edits.some((e) => e.active && e.to === n.id)) }
	);
	const inventory = $derived((every && whole) || few);
	/** The kinds that wait in the filter at the start. */
	const aside = (one: Arrangement): ReadonlySet<string> => (one === 'kind' ? new Set() : ASIDE);
	const arranged = $derived(tools ? by : 'kind');
	const dataset = $derived(records.data);
	const people = $derived(records.people);
	const busy = $derived(records.busy);
	const graph = $derived(join(dataset, inventory, data.bridge, scope));
	const nodes = $derived(graph.nodes);
	const links = $derived(graph.links);
	const byId = $derived(new Map(nodes.map((n) => [n.id, n])));
	const regions = $derived(arrange(nodes, links, arranged));
	const initial = untrack(() => data.at);
	let mode = $state<string>(untrack(() => data.view));
	let flat = $state(untrack(() => data.flat));
	const drawn = $derived(mode === 'Graph');
	/** The graph loads when somebody opens it, and then stays as it was left. */
	let opened = $state(untrack(() => data.view === 'Graph'));
	$effect(() => {
		if (drawn) opened = true;
	});
	/** Only a choice of the owner counts, not what a link asked for. */
	const remember = () => keepChoice({ scope, view: mode === 'List' ? 'list' : flat ? 'graph' : 'space' });
	let selected = $state(initial);
	let trip = $state(initial.startsWith('trip:') || initial.startsWith('film:') ? initial : '');
	let year = $state(''),
		day = $state(''),
		layer = $state('');
	// The search and these filters apply to every view.
	let search = $state(untrack(() => data.q ?? '')),
		searching = $state(false),
		hidden = $state.raw<ReadonlySet<string>>(untrack(() => aside(data.by))),
		sources = $state(EVERY_SOURCE),
		linkedOnly = $state(false);
	let filter = $state(''),
		destination = $state(''),
		finding = $state(false);
	let history = $state<
		{ region: string; id: string; trip: string; year: string; day: string; layer: string; mode: string }[]
	>([]);
	let inspector: HTMLElement;
	let region = $state(initial.startsWith('city:') || initial.startsWith('country:') ? initial : '');
	const regionPoints = $derived.by(() => {
		if (!region) {
			const focus = byId.get(selected);
			if (focus?.kind === 'destination' && located(focus) && !trip && !year && !layer && !route.places.some(p => p.id === selected))
				return [...route.places, focus];
			return route.places;
		}
		if (region.startsWith('person:')) {
			const met = new Set(links.filter((e) => e.from === region && e.relation === 'meeting').map((e) => e.to));
			return route.places.filter((p) => met.has(p.id));
		}
		const members = new Set(links.filter((e) => e.to === region).map((e) => e.from));
		for (const e of links) if (e.relation === 'city' && members.has(e.to)) members.add(e.from);
		return route.places.filter((p) => members.has(p.id));
	});
	const meetings = $derived(
		new Map(links.filter((e) => e.relation === 'meeting').map((e) => [e.to, byId.get(e.from)!.label]))
	);
	const linksHere = $derived(new Set(links.flatMap((e) => [e.from, e.to])));
	const sorted = $derived([...nodes].sort((a, b) => a.label.localeCompare(b.label)));
	const visible = $derived(filtered(nodes, links, { hidden, sources, linkedOnly }));
	const hits = $derived(searchIn(nodes.filter((n) => visible.shown.has(n.id)), search));
	/** What the search found, until somebody chooses a record. */
	const found = $derived(searching && search.trim() ? new Set(hits.map((n) => n.id)) : undefined);
	const areas = $derived.by(() => {
		const counts = new Map<string, number>();
		for (const n of nodes) counts.set(categoryOf(n.kind), (counts.get(categoryOf(n.kind)) ?? 0) + 1);
		return [...counts].map(([name, count]) => ({ name, count })).sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
	});
	/** What differs from the start of this view. */
	const filters = $derived(areas.filter((a) => hidden.has(a.name) !== aside(arranged).has(a.name)).length + SOURCES.filter((_, i) => !(sources & (1 << i))).length + Number(linkedOnly) + Number(people) + Number(scope !== 'Life' && every !== (arranged !== 'kind')));
	const mapped = $derived(regionPoints.filter((p) => visible.shown.has(p.id) && (!found || found.has(p.id))));
	const matching = $derived(
		(search.trim() ? hits : sorted).filter(
			(n) =>
				visible.shown.has(n.id) &&
				(!filter ||
					(filter === 'unlinked'
						? !linksHere.has(n.id)
						: filter === 'missing'
							? n.kind === 'place' && n.lat === undefined
							: filter === 'findings'
								? n.findings
								: filter === 'urgent'
									? n.urgent
									: filter === 'films'
										? n.kind === 'film' && !linkedFilms.has(n.id)
										: n.status === filter))
		)
	);
	const linkedFilms = $derived(new Set(links.filter((e) => e.relation === 'film').map((e) => e.from)));
	const route = $derived(journey(nodes, links, trip, year, layer, day));
	const path = $derived(destination ? pathBetween(visible.links, selected, destination) : []);
	/** How many tools can stand between the selected tool and a project. */
	let between = $state<number>(BETWEEN[1]);
	/** Cross-layer blast radius highlight and depth. */
	let impacting = $state(untrack(() => Boolean(data.impact && initial)));
	let impactHops = $state(3);
	let lastSelected = untrack(() => initial);
	$effect.pre(() => {
		if (selected !== lastSelected) {
			lastSelected = selected;
			impacting = false;
		}
	});
	const record = $derived(byId.get(selected));
	const impact = $derived(selected ? blastRadius(nodes, links, selected, impactHops) : undefined);
	const thread = $derived(record?.kind === 'goal' ? goalThread(nodes, links, record.id) : []);
	/** The records that have more to say than their links: what a tool reaches, and the tools of a project. */
	const inWorkshop = $derived(scope !== 'Life' && record && (isTool(record.kind) || isUser(record.kind)) ? record : undefined);
	const everything = $derived(survey((whole ?? data.technology).nodes, (whole ?? data.technology).links));
	/** A project of the vault without a repository has nothing here. */
	const known = $derived(inWorkshop && everything.byId.has(inWorkshop.id) ? everything : undefined);
	const reached = $derived(known && isTool(inWorkshop!.kind) ? reachOf(known, inWorkshop!.id, between) : undefined);
	/** The section above the links names these already. */
	const TOLD: ReadonlySet<Relation> = new Set(['uses', 'madeFrom']);
	let missed = $state(false);
	async function load() {
		const response = await fetch('/api/explore?technology=all', { cache: 'no-store' });
		if (!response.ok) throw new Error('Cannot load the packages. Check the connection and try again.');
		whole = (await response.json()) as PageData['technology'];
		missed = false;
	}
	/** The graph can leave out packages, but an answer about a tool needs all of them. */
	const lacking = $derived(Boolean(inWorkshop) && !whole);
	$effect(() => {
		if (lacking) load().catch(() => (missed = true));
	});
	/** How the filter names the sources of links. */
	const KNOWN = { record: 'Written down', found: 'Worked out', inventory: 'Inventory', confirmed: 'Confirmed' };
	let filtering = $state(false);
	const address = (node: ExploreNode) =>
		node.href + (node.id === initial && data.version ? '&version=' + encodeURIComponent(data.version) : '');
	const empty = () => {
		destination = '';
		finding = false;
	};
	function pick(id: string, fromList = false) {
		if (id !== selected) {
			history = [...history.slice(-39), { region, id: selected, trip, year, day, layer, mode }];
			selected = id;
			const node = byId.get(id);
			if (node?.kind === 'person' || node?.kind === 'city' || node?.kind === 'country') {
				region = id;
				trip = '';
				year = '';
				day = '';
				layer = '';
			} else if (node?.kind === 'trip' || node?.kind === 'film' || !id) {
				region = '';
				trip = id;
				year = '';
				day = '';
				layer = '';
			} else if (node?.kind === 'place' || node?.kind === 'footage' || node?.kind === 'destination' || node?.kind === 'event') {
				if (!regionPoints.some((p) => p.id === id)) {
					region = '';
					trip = '';
					year = '';
					day = '';
					layer = '';
				}
			}
		}
		if (fromList) mode = 'Graph';
		searching = false;
		empty();
		inspector?.scrollTo(0, 0);
	}
	function back() {
		const previous = history.pop();
		if (!previous) return;
		({ region, id: selected, trip, year, day, layer, mode } = previous);
		empty();
	}
	function mapTrip(id: string) {
		const currentYear = year;
		pick(id);
		region = '';
		year = currentYear;
		trip = id;
		day = '';
		layer = '';
	}
	function togglePeople() {
		empty();
		if (!people) void records.showPeople();
		else {
			records.hidePeople();
			history = [];
			if (region.startsWith('person:')) region = '';
			if (selected.startsWith('person:') || selected.startsWith('circle:')) selected = '';
			search = '';
			if (['meeting', 'people', 'hosts'].includes(layer)) layer = '';
		}
	}
	function find() {
		searching = true;
		if (mode === 'Map' && hits.length) mapTrip('');
	}
	/** Goes to the best record, and with the next Return to the one after it. */
	function next() {
		const list = mode === 'List' ? matching : hits;
		const to = list[(list.findIndex((n) => n.id === selected) + 1) % (list.length || 1)];
		if (to) pick(to.id, mode === 'List');
	}
	function toggle(area: string) {
		const rest = new Set(hidden);
		if (!rest.delete(area)) rest.add(area);
		hidden = rest;
	}
	function clearFilters() {
		hidden = new Set();
		sources = EVERY_SOURCE;
		linkedOnly = false;
	}
	/** A record that the new scope does not have cannot stay selected. */
	function narrow() {
		if (by !== 'kind') leave();
		if (selected && !byId.has(selected)) selected = '';
		if (tools && mode === 'Map') mode = 'Graph';
		history = [];
		hidden = new Set();
		filter = '';
		empty();
	}
	async function togglePackages() {
		if (every) return void (every = false);
		await records.run(async () => {
			if (!whole) await load();
			every = true;
		});
	}
	/** The other scopes have the records in their usual places. */
	function leave() {
		by = wanted = 'kind';
		every = false;
		replaceState('/explore', {});
	}
	/** The same as the address `?by=`, so a reload shows it again. */
	async function group(next: Arrangement) {
		const before = by;
		wanted = next;
		if (next === 'kind') {
			leave();
			if (selected && !byId.has(selected)) selected = '';
			remember();
		} else {
			await records.run(async () => {
				if (!whole) await load();
				every = true;
				by = next;
				replaceState('/explore?by=' + next, {});
			});
		}
		wanted = by;
		// Between two arrangements the filter stays as somebody set it.
		if ((before === 'kind') !== (by === 'kind')) hidden = aside(by);
	}
	const ARRANGED: Record<Arrangement, string> = { kind: 'Kind', area: 'Area', folder: 'Folder' };
	const placeOf = (id: string) => `/explore?${by === 'kind' ? 'scope=' + scope.toLowerCase() : 'by=' + by}&at=${encodeURIComponent(id)}`;
	const recent = $derived(
		nodes.filter((n) => n.kind === 'trip' || n.kind === 'film').sort((a, b) => (b.start ?? '').localeCompare(a.start ?? ''))
	);
	const templates = $derived(tools ? sorted.filter((n) => n.kind === 'template') : []);
	const overview = $derived(
		tools ? nodes.filter((n) => n.findings).sort((a, b) => (b.findings ?? 0) - (a.findings ?? 0)) : recent
	);
	const notices = $derived(
		[
			...(scope === 'Life' ? [] : data.technology.ages.map((a) => a.label + ' ' + a.state)),
			...(tools || dataset.filmDate ? [] : ['Film index unavailable'])
		].join(' · ')
	);
</script>

{#snippet row(n: ExploreNode, description: string, fromList = false)}
	<button class={['row', { chosen: n.id === selected }]} onclick={() => pick(n.id, fromList)}>
		<span><strong>{n.label}</strong><small>{description}</small></span>
		{#if n.findings}<span class="issue">{n.findings} {n.findings === 1 ? 'finding' : 'findings'}</span>{/if}
		<span aria-hidden="true">›</span>
	</button>
{/snippet}

{#snippet workshop()}
	{#if thread.length}
		<GoalThread stages={thread} onselect={(id) => pick(id)} />
	{/if}
	{#if impact && impact.items.length}
		<Impact result={impact} active={impacting} bind:hops={impactHops} ontoggle={(next) => (impacting = next)} onselect={(id) => pick(id)} />
	{/if}
	{#if known && inWorkshop}
		<Reach record={inWorkshop} survey={known} reach={reached} bind:between partial={missed && lacking} href={placeOf} onselect={(id) => byId.has(id) && (pick(id), true)} />
	{/if}
{/snippet}

<svelte:window
	onpointerdown={(e) => {
		if (filtering && !(e.target as Element).closest('.filter')) filtering = false;
	}}
	onkeydown={(e) => {
		if (filtering && e.key === 'Escape') filtering = false;
	}}
/>
<div data-wide data-sveltekit-reload class="explore">
	<div class="top">
		<h1>Explore</h1>
		<div class="segments views">
			{#each tools ? ['Graph', 'List'] : ['Graph', 'Map', 'List'] as v}
				<label><input name="view" type="radio" value={v} checked={mode === v} onchange={() => (v === 'Map' ? goto(mapHref(selected, { scope, q: search })) : ((mode = v), remember()))} />{v}</label>
			{/each}
		</div>
	</div>
	{#if notices}<p class="muted small">{notices}</p>{/if}
	<div class="bar">
		<div class="find">
			<input
				class="input"
				type="search"
				aria-label="Find a record"
				placeholder={tools ? 'Find a project or package' : 'Find a record'}
				bind:value={search}
				oninput={find}
				onkeydown={(e) => {
					if (e.key === 'Enter') next();
				}}
			/>
			{#if search.trim()}<span class="small muted number" role="status">{hits.length} found</span>{/if}
		</div>
		<details class="filter hues" bind:open={filtering}>
			<summary class="button" aria-label="Filter">
				<svg viewBox="0 0 24 24" class="icon" aria-hidden="true"><path d="M4 7h16M7 12h10M10 17h4" /></svg>
				<span class="word">Filter</span>{#if filters}<span class="badge number">{filters}</span>{/if}
			</summary>
			<div class="sheet glass">
				<div class="kinds" role="group" aria-label="Kinds to show">
					{#each areas as { name, count } (name)}
						<button type="button" aria-pressed={!hidden.has(name)} onclick={() => toggle(name)}>
							<i data-area={name}></i><span>{name}</span><span class="number muted">{count}</span>
						</button>
					{/each}
				</div>
				<div class="sources" role="group" aria-labelledby="known">
					<h2 id="known" class="small muted">Links</h2>
					{#each SOURCES as source, i}
						<label class="check"><input type="checkbox" checked={(sources & (1 << i)) !== 0} onchange={() => (sources ^= 1 << i)} />{KNOWN[source]}</label>
					{/each}
				</div>
				<label class="check"><input type="checkbox" bind:checked={linkedOnly} />Only linked records</label>
				{#if scope !== 'Life'}
					<label class="check"><input type="checkbox" checked={every} disabled={busy} onchange={togglePackages} />Packages without findings too</label>
				{/if}
				{#if nodes.some((n) => n.findings || n.urgent)}
					<p class="small muted marks">
						<span><svg viewBox="0 0 16 16" class="warn" aria-hidden="true"><circle cx="8" cy="8" r="6" stroke-dasharray="3.6 2.7" /></svg>Finding</span>
						<span><svg viewBox="0 0 16 16" class="danger" aria-hidden="true"><circle cx="8" cy="8" r="6" /><circle cx="12.4" cy="3.6" r="2" class="full" /></svg>Urgent</span>
					</p>
				{/if}
				<div class="actions">
					{#if !tools}
						<button class="button" aria-pressed={people} disabled={busy} onclick={togglePeople}>{people ? 'Hide people' : 'Show people'}</button>
					{/if}
					{#if scope !== 'Life'}<a class="button quiet" href="/map">Groups</a>{/if}
					{#if hidden.size || sources !== EVERY_SOURCE || linkedOnly}<button class="button quiet" onclick={clearFilters}>Show all</button>{/if}
				</div>
			</div>
		</details>
		<div class="segments scope">
			{#each SCOPES as v}
				<label><input name="scope" type="radio" value={v} bind:group={scope} onchange={() => (narrow(), remember())} />{v}</label>
			{/each}
		</div>
		{#if mode === 'Map'}
			<select
				class="input"
				aria-label="Year"
				value={year}
				onchange={(e) => {
					mapTrip('');
					year = e.currentTarget.value;
				}}
			>
				<option value="">All years</option>
				{#each route.years as value}<option>{value}</option>{/each}
			</select>
			<select class="input" aria-label="Trip or film" value={trip} onchange={(e) => mapTrip(e.currentTarget.value)}>
				<option value="">All trips and films</option>
				{#each route.matching as n}<option value={n.id}>{n.label} · {n.sample ? 'Example' : n.start ?? n.kind}</option>{/each}
			</select>
			{#if region}<button class="button" onclick={() => mapTrip('')}>Clear {byId.get(region)?.label}</button>{/if}
			{#if trip && route.dates.length}
				<select class="input" aria-label="Day" bind:value={day}>
					<option value="">All days</option>
					{#each route.dates as date}<option>{date}</option>{/each}
				</select>
			{/if}
			{#if !trip && !year}
				<select class="input" aria-label="Layer" bind:value={layer}>
					<option value="">All locations</option><option value="places">Saved places</option><option value="events">Events</option><option value="stop">
						Scheduled
					</option>
					{#if people}<option value="hosts">Where I can stay</option><option value="people">Where people live</option><option value="meeting">Meeting places</option>{/if}
					<option value="destination">Named destinations</option><option value="visit">Visited</option><option value="alternative">Alternatives</option><option value="footage">
						Film locations
					</option>
				</select>
			{/if}
		{:else if mode === 'List'}
			{#if tools}
				<select class="input" aria-label="Arrange by" value={wanted} onchange={(e) => group(e.currentTarget.value as Arrangement)}>
					{#each ARRANGEMENTS as one}<option value={one}>By {ARRANGED[one].toLowerCase()}</option>{/each}
				</select>
			{/if}
			<select class="input" aria-label="Review" bind:value={filter}>
				<option value="">All records</option>
				<option value="unlinked">Without links</option>
				{#if tools}
					<option value="findings">With findings</option><option value="urgent">Urgent</option>
					{#each ['adopt', 'trial', 'assess', 'hold', 'To confirm'] as verdict}<option>{verdict}</option>{/each}
				{:else}
					<option value="missing">Missing coordinates</option><option value="films">Films to link</option>
				{/if}
			</select>
		{/if}
	</div>
	<div class="workspace">
		<section class="stage panel" aria-label={mode}>
			<!-- It stays while another view is open, so it is where somebody left it. -->
			<div hidden={!drawn} class="view">
				{#if opened && nodes.length}
					<Space {nodes} {links} {regions} ways={impacting && impact?.ways.length ? impact.ways : reached?.ways} shown={visible.shown} {sources} {found} {selected} {path} bind:flat={() => flat, (value) => ((flat = value), remember())} onselect={(id) => pick(id)} onback={() => (history.length ? back() : pick(''))}>
						{#if selected}
							<div class="trace">
								{#if finding}
									<select aria-label="Path destination" class="input glass" bind:value={destination}>
										<option value="">Connect to…</option>
										{#each sorted.filter((n) => n.id !== selected) as n}<option value={n.id}>{n.label} · {n.kind}</option>{/each}
									</select>
								{/if}
								<button class="button glass" onclick={() => ([finding, destination] = [!finding, ''])}>{finding ? 'End path' : 'Find a path'}</button>
								{#if destination && !path.length}<p class="small glass" role="status">No path within four links.</p>{/if}
							</div>
						{:else if tools}
							<div class="segments glass arranged" role="radiogroup" aria-label="Arrange by">
								{#each ARRANGEMENTS as one}<label><input type="radio" name="arranged" value={one} checked={wanted === one} onchange={() => group(one)} />{ARRANGED[one]}</label>{/each}
							</div>
						{/if}
					</Space>
				{:else if !nodes.length}<p class="empty">No records available.</p>{/if}
			</div>
			{#if !tools}
				<div hidden={mode !== 'Map'} class="view">
					{#if mapped.length}<World
							{meetings}
							points={mapped}
							stops={route.line}
							{selected}
							onselect={(id) => pick(id)}
						/>
					{:else}<p class="empty">
							No coordinates for this selection. <button
								class="button"
								onclick={() => {
									mapTrip('');
									year = '';
									search = '';
									clearFilters();
								}}
							>
								All locations
							</button>
						</p>{/if}
				</div>
			{/if}
			{#if mode === 'List'}
				<div class="list">
					<p class="muted small" role="status">{matching.length} of {nodes.length} records</p>
					{#each regions ? sections(matching, regions) : [{ title: '', nodes: matching }] as { title, nodes: list } (title)}
						{#if title}<h2 class="region">{title} <span class="number muted">{list.length}</span></h2>{/if}
						{#each list as n (n.id)}{@render row(n, [n.kind, n.detail].filter(Boolean).join(' · '), true)}{/each}
					{/each}
					{#if !matching.length}<button
							class="button"
							onclick={() => {
								search = '';
								filter = '';
								clearFilters();
							}}
						>
							Clear search and filters
						</button>{/if}
				</div>
			{/if}
		</section>
		<aside class="panel" bind:this={inspector} aria-label="Details">
			<Inspector
				{nodes} {links} suggestions={dataset.suggestions} {selected} path={path} {people} {busy} {address}
				trail={history.map((step) => byId.get(step.id)?.label ?? (tools ? 'Workshop' : 'Life'))}
				indexed={dataset.filmDate}
				overview={tools ? 'Workshop' : 'Life'}
				onselect={(id) => pick(id)}
				onback={back}
				onconnect={(from, to, relation, active) => (empty(), void records.connect(from, to, relation, active))}
				onfindpath={() => {
					finding = !finding;
					if (!finding) destination = '';
					else if (!drawn) mode = 'Graph';
				}}
				offered={data.offered} onact={records.act.bind(records)}
				extra={known || thread.length || (impact && impact.items.length) ? workshop : undefined} told={known ? TOLD : undefined}
			>
				{#if templates.length}
					<h2>Templates</h2>
					{#each templates as n (n.id)}{@render row(n, n.detail)}{/each}
				{/if}
				<h2>{tools ? 'Findings' : 'Journeys & films'}</h2>
				<p class="small muted">{nodes.length} records · {links.length} connections</p>
				{#each overview as n}
					{@render row(n, [n.kind, n.detail].filter(Boolean).join(' · '))}
				{:else}<p class="muted">Nothing here yet. Open the list for all records.</p>{/each}
			</Inspector>
			<footer class="small">
				<a href={tools ? '/explore?scope=life' : '/explore?tools=1'}>{tools ? 'Explore life' : 'Technology graph'}</a>
				<a href="/atlas/data">Ontology &amp; data</a>
				<a href="/atlas">System layers</a>
				{#if !tools}<a href="/api/explore" download="connections.json">Export without people</a>{/if}
			</footer>
		</aside>
	</div>
	<div class="saved"><Notice links={records} /></div>
</div>

<style>
	.explore {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.8rem;
		min-width: 0;
	}
	.top,
	.bar,
	footer {
		display: flex;
		align-items: center;
		gap: 0.55rem;
		flex-wrap: wrap;
	}
	.top,
	footer {
		justify-content: space-between;
	}
	.top h1 {
		font-size: clamp(1.75rem, 3vw, 2.4rem);
		line-height: 1.15;
		letter-spacing: -0.04em;
	}
	.bar .input {
		border-radius: 1.4rem;
		background-color: var(--glass);
		border-color: var(--line);
		flex: 1 1 9rem;
		min-width: 0;
		width: 0;
		max-width: 100%;
	}
	/* It floats, so that a selection does not move the picture. */
	.trace {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.trace > * {
		border-radius: 1.5rem;
		background-color: var(--glass);
		box-shadow: var(--raise);
	}
	.trace select {
		width: 12rem;
		max-width: 100%;
		min-height: var(--target);
		border: 0;
		font-size: 0.9375rem;
	}
	.trace p {
		padding: 0.5rem 0.875rem;
	}
	.arranged {
		border-radius: 1.5rem;
		background: var(--glass);
		box-shadow: var(--raise);
	}
	.arranged label {
		padding: 0 0.625rem;
	}
	.region {
		padding: 1rem 0.35rem 0.25rem;
		font-size: 1rem;
		letter-spacing: -0.01em;
	}
	.find {
		position: relative;
		display: flex;
		flex: 1 1 13rem;
		min-width: 0;
	}
	.find .input {
		padding-inline: 1.125rem;
	}
	.find span {
		position: absolute;
		top: 50%;
		right: 2.75rem;
		translate: 0 -50%;
		pointer-events: none;
	}
	.filter {
		position: relative;
	}
	.badge {
		min-width: 1.25rem;
		padding: 0 0.375rem;
		border-radius: 1rem;
		background: var(--accent);
		color: var(--on-accent);
		font-size: 0.8125rem;
		line-height: 1.25rem;
		text-align: center;
	}
	.sheet {
		position: absolute;
		z-index: 5;
		top: calc(100% + 0.5rem);
		right: 0;
		display: grid;
		gap: 0.75rem;
		width: min(25rem, calc(100vw - 2 * var(--gutter)));
		max-height: min(36rem, 100svh - 20rem);
		overflow: auto;
		padding: 0.875rem;
		border-radius: 1.5rem;
		background: var(--glass-strong);
		box-shadow: var(--shadow);
		scrollbar-width: thin;
	}
	.kinds {
		display: grid;
		grid-template-columns: 1fr 1fr;
	}
	.kinds button {
		display: grid;
		grid-template-columns: auto minmax(0, 1fr) auto;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
		padding: 0 0.625rem;
		border: 0;
		border-radius: 0.875rem;
		background: none;
		font-size: 0.9375rem;
		text-align: left;
		cursor: pointer;
	}
	.kinds button:hover {
		background: var(--fill);
	}
	.kinds button[aria-pressed='false'] {
		color: var(--muted);
	}
	.kinds button[aria-pressed='false'] i {
		background: none;
		box-shadow: inset 0 0 0 1.5px var(--control-line);
	}
	.kinds button[aria-pressed='false'] span:nth-child(2) {
		text-decoration: line-through;
		text-decoration-color: var(--control-line);
	}
	.sources {
		display: grid;
		grid-template-columns: 1fr 1fr;
		padding-top: 0.625rem;
		border-top: 1px solid var(--line);
	}
	.sources h2 {
		grid-column: 1 / -1;
		margin: 0;
		padding: 0 0.625rem;
		font-size: 0.875rem;
		letter-spacing: 0;
	}
	.check {
		display: flex;
		align-items: center;
		gap: 0.625rem;
		min-height: var(--target);
		padding: 0 0.625rem;
		font-size: 0.9375rem;
		cursor: pointer;
	}
	.check input {
		accent-color: var(--accent);
	}
	.marks,
	.marks span {
		display: flex;
		align-items: center;
		gap: 0.375rem;
	}
	.marks {
		gap: 1rem;
		padding: 0 0.5rem;
	}
	.marks svg {
		width: 1rem;
		height: 1rem;
		fill: none;
		stroke: currentColor;
		stroke-width: 1.75;
	}
	.marks .warn {
		color: var(--warn);
	}
	.marks .danger {
		color: var(--danger);
	}
	.marks .full {
		fill: currentColor;
	}
	.sheet .actions {
		margin: 0;
	}
	.workspace {
		display: grid;
		grid-template-columns: minmax(0, 1fr) clamp(17rem, 25vw, 23rem);
		gap: 1rem;
	}
	.panel {
		height: clamp(28rem, calc(100svh - 13rem), 62rem);
		min-width: 0;
	}
	.stage {
		padding: 0;
		overflow: hidden;
	}
	.view {
		height: 100%;
	}
	.list,
	aside {
		overflow: auto;
		padding: 1rem;
		scrollbar-width: thin;
	}
	.list {
		height: 100%;
	}
	h2 {
		font-size: 1.52rem;
		letter-spacing: -0.035em;
		margin: 0.2rem 0;
		overflow-wrap: anywhere;
	}
	footer {
		border-top: 1px solid var(--line);
		margin-top: 1rem;
		padding-top: 1rem;
		font-size: 0.95rem;
	}
	.row {
		flex-wrap: nowrap;
		border: 0;
		background: transparent;
		color: inherit;
		cursor: pointer;
		display: flex;
		align-items: center;
		justify-content: space-between;
		text-align: left;
		width: 100%;
		min-width: 0;
		gap: 0.55rem;
		min-height: 44px;
		padding: 0.65rem 0.35rem;
		border-radius: 0.9rem;
		overflow-wrap: anywhere;
	}
	.row strong,
	.row small {
		display: block;
	}
	.row small {
		font-size: 0.82rem;
		color: var(--muted);
	}
	.row:hover,
	.row.chosen {
		background: var(--fill);
	}
	.issue {
		font-size: 0.8rem;
		color: var(--danger);
	}
	@media (width < 69rem) {
		.workspace {
			grid-template-columns: minmax(0, 1fr);
			min-width: 0;
			gap: 0.6rem;
		}
		.stage {
			height: clamp(25rem, 54svh, 39rem);
		}
		aside.panel {
			height: auto;
			overflow: visible;
		}
	}
	@media (width < 40rem) {
		.scope {
			order: -1;
			flex: 1 0 100%;
			min-width: 0;
		}
		/* The badge still says that a filter is on. */
		.word {
			position: absolute;
			clip-path: inset(50%);
		}
		.segments label {
			flex: 1;
			justify-content: center;
			padding: 0 0.4rem;
		}
		.bar .input {
			flex-basis: 8rem;
		}
		.explore,
		.workspace {
			gap: 0.55rem;
		}
		aside {
			padding: 0.75rem;
		}
		.bar {
			gap: 0.4rem;
		}
		.stage {
			height: clamp(23.75rem, calc(100svh - 25.5rem), 38rem);
		}
	}
	/* It floats, because the details can be far below the top of the page on a phone. */
	.saved {
		position: fixed;
		z-index: 6;
		inset: auto var(--gutter) calc(var(--bar) + 0.75rem);
		pointer-events: none;
	}
	/* A finger on it moves the picture, so the page keeps some room to scroll. */
	.stage {
		max-height: calc(100svh - 7rem);
	}
</style>
