<script lang="ts">
	import { untrack } from 'svelte';
	import type { PageData } from './$types.js';
	import Space from '#lib/explore/Space.svelte';
	import World from '#lib/explore/World.svelte';
	import LocalFilm from '#lib/explore/LocalFilm.svelte';
	import { located } from '#lib/explore/geo.js';
	import { EVERY_SOURCE, filtered, search as searchIn } from '#lib/explore/filter.js';
	import { categoryOf, pathBetween } from '#lib/explore/graph.js';
	import { journey, neighbours } from '#lib/explore/journey.js';
	import { join, SCOPES, type Scope } from '#lib/explore/ontology.js';
	import { connections, reason, SOURCES } from '#lib/explore/relations.js';
	import type { ExploreData, ExploreNode, ExploreLink } from '#lib/explore/types.js';
	import type { life } from '#lib/server/explore/data.js';

	let { data }: { data: PageData } = $props();
	type Life = ReturnType<typeof life>;
	type Edit = Life['edits'][number];
	let scope = $state<Scope>(untrack(() => data.scope));
	const tools = $derived(scope === 'Technology');
	/** With every package, after somebody asked for them. */
	let inventory = $state.raw<ExploreData>();
	let local = $state.raw<Life>();
	let people = $state(false),
		busy = $state(false),
		error = $state('');
	let undo = $state<Edit>();
	const dataset: ExploreData = $derived(local ?? data.dataset);
	const graph = $derived(join(dataset, inventory ?? data.technology, data.bridge, scope));
	const nodes = $derived(graph.nodes);
	const links = $derived(graph.links);
	const byId = $derived(new Map(nodes.map((n) => [n.id, n])));
	const initial = untrack(() => data.at);
	let mode = $state<string>(untrack(() => data.view));
	let flat = $state(untrack(() => data.flat));
	const drawn = $derived(mode === 'Graph');
	/** The graph loads when somebody opens it, and then stays as it was left. */
	let opened = $state(untrack(() => data.view === 'Graph'));
	$effect(() => {
		if (drawn) opened = true;
	});
	let selected = $state(initial);
	let trip = $state(initial.startsWith('trip:') || initial.startsWith('film:') ? initial : '');
	let year = $state(''),
		day = $state(''),
		layer = $state('');
	// The search and these filters apply to every view.
	let search = $state(''),
		searching = $state(false),
		hidden = $state.raw<ReadonlySet<string>>(new Set()),
		sources = $state(EVERY_SOURCE),
		linkedOnly = $state(false);
	let filter = $state(''),
		destination = $state(''),
		finding = $state(false);
	let linking = $state(false),
		target = $state('');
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
	const record = $derived(byId.get(selected));
	const adjacent = $derived(neighbours(links, selected).sort((a, b) => rank(a.edge) - rank(b.edge)));
	const rank = (e: ExploreLink) =>
		e.relation === 'film' ? -2 : e.relation === 'companion' || e.relation === 'meeting' ? -1 : (e.order ?? Infinity);
	const meetings = $derived(
		new Map(links.filter((e) => e.relation === 'meeting').map((e) => [e.to, byId.get(e.from)!.label]))
	);
	const options = $derived(connections.filter((c) => c.from === record?.kind || c.to === record?.kind));
	const available = $derived(options.filter((c) => people || (c.from !== 'person' && c.to !== 'person')));
	let action = $state(0);
	const rule = $derived(available[action]);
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
	const filters = $derived(areas.filter((a) => hidden.has(a.name)).length + SOURCES.filter((_, i) => !(sources & (1 << i))).length + Number(linkedOnly) + Number(people) + Number(Boolean(inventory)));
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
	const proposed = $derived((dataset.suggestions ?? []).flatMap(s => {
		const node = byId.get(s.from === selected ? s.to : s.to === selected ? s.from : '');
		return node ? [{ ...s, node }] : [];
	}));
	/** How the filter names the sources of links. */
	const KNOWN = { record: 'Written down', found: 'Worked out', inventory: 'Inventory', confirmed: 'Confirmed' };
	let filtering = $state(false);
	const endpoint = (withPeople: boolean) => (withPeople ? '/api/records/people/explore' : '/api/explore');
	const choices = $derived(
		sorted.filter((n) => n.id !== selected && n.kind === (rule?.from === record?.kind ? rule?.to : rule?.from))
	);
	const address = (node: ExploreNode) =>
		node.href + (node.id === initial && data.version ? '&version=' + encodeURIComponent(data.version) : '');
	const empty = () => {
		destination = '';
		finding = false;
		linking = false;
		action = 0;
		target = '';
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
	async function reload(include: boolean) {
		const response = await fetch(endpoint(include), { cache: 'no-store' });
		if (!response.ok) throw new Error('Cannot load connections. Check the connection and try again.');
		local = (await response.json()) as Life;
		people = include;
	}
	async function togglePeople() {
		const includePeople = !people;
		error = '';
		busy = true;
		empty();
		if (people) {
			people = false;
			local = undefined;
			history = [];
			undo = undefined;
			if (region.startsWith('person:')) region = '';
			if (selected.startsWith('person:') || selected.startsWith('circle:')) selected = '';
			search = '';
			if (['meeting', 'people', 'hosts'].includes(layer)) layer = '';
		}
		try {
			await reload(includePeople);
		} catch (e) {
			error = (e as Error).message;
		} finally {
			busy = false;
		}
	}
	function connect(to: string, from: string, relation: string, active = true) {
		const edits = local?.edits ?? ('edits' in data.dataset ? data.dataset.edits : []);
		const old = edits.find((e) => e.from === from && e.to === to && e.relation === relation);
		if (old?.active === active) {
			error = 'This connection is already saved.';
			return;
		}
		void save({ from, to, relation, active, revision: old?.revision ?? 0 });
	}
	async function save(edit: Edit) {
		if (busy) return;
		error = '';
		busy = true;
		try {
			const response = await fetch(endpoint(people), {
				method: 'POST',
				headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
				body: JSON.stringify(edit)
			});
			const result = await response.json();
			if (!response.ok) {
				if (response.status === 409) await reload(people);
				throw new Error(result.error || 'Could not save this link.');
			}
			undo = { ...edit, active: !edit.active, revision: result.revision };
			empty();
			await reload(people);
		} catch (e) {
			error = (e as Error).message;
		} finally {
			busy = false;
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
		if (selected && !byId.has(selected)) selected = '';
		if (tools && mode === 'Map') mode = 'Graph';
		history = [];
		hidden = new Set();
		filter = '';
		empty();
	}
	async function togglePackages() {
		if (inventory) return void (inventory = undefined);
		error = '';
		busy = true;
		try {
			const response = await fetch('/api/explore?technology=all', { cache: 'no-store' });
			if (!response.ok) throw new Error('Cannot load the packages. Check the connection and try again.');
			inventory = (await response.json()) as ExploreData;
		} catch (e) {
			error = (e as Error).message;
		} finally {
			busy = false;
		}
	}
	function linkSelected() {
		if (!target || !rule || !record) return;
		const forward = rule.from === record.kind;
		connect(forward ? target : selected, forward ? selected : target, rule.relation);
	}
	function edgeLabel(e: ExploreLink) {
		return (e.from === selected ? '→ ' : '← ') + reason(e);
	}
	const recent = $derived(
		nodes.filter((n) => n.kind === 'trip' || n.kind === 'film').sort((a, b) => (b.start ?? '').localeCompare(a.start ?? ''))
	);
	const overview = $derived(
		tools ? nodes.filter((n) => n.findings).sort((a, b) => (b.findings ?? 0) - (a.findings ?? 0)) : recent
	);
	const notices = $derived(
		[
			...(scope === 'Life' ? [] : data.technology.ages.map((a) => a.label + ' ' + a.state)),
			...(tools || (local?.filmDate ?? data.dataset.filmDate) ? [] : ['Film index unavailable'])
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
				<label><input name="view" type="radio" value={v} bind:group={mode} />{v}</label>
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
					<label class="check"><input type="checkbox" checked={Boolean(inventory)} disabled={busy} onchange={togglePackages} />Packages without findings too</label>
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
				<label><input name="scope" type="radio" value={v} bind:group={scope} onchange={narrow} />{v}</label>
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
	{#if error}<p role="alert">{error}</p>{/if}
	{#if undo}<div role="status">
			Link {undo.active ? 'removed' : 'saved'}
			<button class="button" disabled={busy} onclick={() => undo && save(undo)}>Undo</button>
		</div>{/if}
	<div class="workspace">
		<section class="stage panel" aria-label={mode}>
			<!-- It stays while another view is open, so it is where somebody left it. -->
			<div hidden={!drawn} class="view">
				{#if opened && nodes.length}
					<Space {nodes} {links} shown={visible.shown} {sources} {found} {selected} {path} bind:flat onselect={(id) => pick(id)} onback={() => (history.length ? back() : pick(''))}>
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
					{#each matching as n (n.id)}{@render row(n, [n.kind, n.detail].filter(Boolean).join(' · '), true)}{/each}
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
			<div class="heading">
				<span class="small">{record?.kind ?? (tools ? 'Workshop' : 'Life')}</span>
				{#if history.length}<button class="button quiet" onclick={back}>‹ Back</button>{/if}
			</div>
			{#if record}
				<h2>{record.label}</h2>
				<p class="muted">{record.detail}</p>
				{#if record.kind === 'destination' && !record.id.startsWith('destination:film-area-')}
					<p class="muted small">Approximate location from <a href="https://www.geonames.org/" rel="noreferrer">GeoNames</a> and CountryInfo.</p>
				{/if}
				{#if record.kind === 'film' && 'filmDate' in data.dataset && data.dataset.filmDate}
					<p class="muted small">Indexed {data.dataset.filmDate.slice(0, 10)}</p>
				{/if}
				{#if record.kind === 'place' && record.lat === undefined}<p class="small">
						No coordinates yet. Open the place to add its position.
					</p>{/if}
				{#if record.findings}<p>{record.findings} {record.findings === 1 ? 'finding' : 'findings'} across versions</p>{/if}
				<div class="actions">
					{#if record.href}<a class="button primary" href={address(record)} data-sveltekit-reload>
							{record.kind === 'scan' && record.detail === 'Gaussian splat' ? 'Walk inside' : 'Open ' + record.kind}
						</a>{/if}
					{#if available.length}
						<button class="button" onclick={() => (linking = !linking)}>{linking ? 'Cancel' : 'Add link'}</button>
					{/if}
				</div>
				{#if linking}
					<div class="editor">
						<select aria-label="Relationship" class="input" bind:value={action} onchange={() => (target = '')}>
							{#each available as c, i}<option value={i}>{c.from} → {c.to} · {c.label}</option>{/each}
						</select>
						<select aria-label="Link to" class="input" bind:value={target}>
							<option value="">Choose a {rule?.from === record.kind ? rule?.to : rule?.from}</option>
							{#each choices as n}<option value={n.id}>{n.label} {n.start ?? ''}</option>{/each}
						</select>
						<button class="button primary" disabled={!target || busy} onclick={linkSelected}>Confirm link</button>
					</div>
				{/if}
				{#if record.kind === 'film'}{#key record.id}<LocalFilm />{/key}{/if}
				{#if path.length && drawn}
					<h3>How they connect</h3>
					{#each path as id, i}
						{const previous = $derived(path[i - 1])}
						{const step = $derived(
							links.find((e) => (e.from === id && e.to === previous) || (e.to === id && e.from === previous))
						)}
						{@render row(byId.get(id)!, step ? (step.from === id ? '← ' : '→ ') + step.label : 'Start')}
					{/each}
				{:else}
					<h3>Connections · {adjacent.length}</h3>
					{#each adjacent as { edge, id }}
						<div class="link">
							{@render row(byId.get(id)!, edgeLabel(edge))}
							{#if edge.source === 'Confirmed'}
								<button
									class="button quiet"
									disabled={busy}
									aria-label={'Remove link to ' + byId.get(id)?.label}
									onclick={() => connect(edge.to, edge.from, edge.relation, false)}
								>
									Remove
								</button>
							{/if}
						</div>
					{:else}<p class="muted small">No links in this view.</p>{/each}
				{/if}
				{#if proposed.length}
					<h3>Possible links · check first</h3>
					{#each proposed as { node: n, reason, from, to, relation }}
						<button
							class="row"
							disabled={busy}
							onclick={() => connect(to, from, relation)}
						>
							<span>Confirm link to {n.label}{n.start ? ' · ' + n.start : ''}<small>{reason}</small></span>
						</button>
					{/each}
				{/if}
			{:else}
				<h2>{tools ? 'Findings' : 'Journeys & films'}</h2>
				<p class="small muted">{nodes.length} records · {links.length} connections</p>
				{#each overview as n}
					{@render row(n, [n.kind, n.detail].filter(Boolean).join(' · '))}
				{:else}<p class="muted">Nothing here yet. Open the list for all records.</p>{/each}
			{/if}
			<footer class="small">
				<a href={tools ? '/explore' : '/explore?tools=1'}>{tools ? 'Explore life' : 'Technology graph'}</a>
				{#if !tools}<a href={endpoint(false)} download="connections.json">Export without people</a>{/if}
			</footer>
		</aside>
	</div>
</div>

<style>
	.explore,
	.editor {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.8rem;
		min-width: 0;
	}
	.top,
	.bar,
	.actions,
	.heading,
	.link,
	footer {
		display: flex;
		align-items: center;
		gap: 0.55rem;
		flex-wrap: wrap;
	}
	.top,
	.heading,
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
		max-height: min(36rem, 72svh);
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
		min-height: calc(var(--target) - 0.375rem);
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
	.heading {
		min-height: 2rem;
		color: var(--accent);
		font-weight: 620;
		text-transform: capitalize;
	}
	h2 {
		font-size: 1.52rem;
		letter-spacing: -0.035em;
		margin: 0.2rem 0;
		overflow-wrap: anywhere;
	}
	h3,
	footer {
		border-top: 1px solid var(--line);
		margin-top: 1rem;
		padding-top: 1rem;
		font-size: 0.95rem;
	}
	.actions,
	.editor {
		margin: 0.8rem 0;
	}
	.editor > * {
		width: 100%;
		min-width: 0;
	}
	.link {
		flex-wrap: nowrap;
	}
	.link > .row {
		flex: 1;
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
		aside {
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
		.heading {
			min-height: 1.6rem;
		}
		.explore,
		.workspace {
			gap: 0.55rem;
		}
		aside {
			padding: 0.75rem;
		}
		.actions {
			margin: 0.5rem 0;
		}
		.bar {
			gap: 0.4rem;
		}
		.stage {
			height: clamp(23.75rem, calc(100svh - 25.5rem), 38rem);
		}
	}
	/* A finger on it moves the picture, so the page keeps some room to scroll. */
	.stage {
		max-height: calc(100svh - 7rem);
	}
</style>
