<script lang="ts">
	import { goto } from '$app/navigation';
	import type { Group, MapNode, OverviewNode, Region } from '#lib/server/map/map.js';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Severity from '#lib/ui/Severity.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import { counted, someOf } from '#lib/ui/text.js';
	import Verdict from '#lib/ui/Verdict.svelte';
	import MapView from './MapView.svelte';

	let { data } = $props();
	const focus = $derived(data.focus);
	const origin = $derived(focus?.node.kind === 'package'
		? { id: focus.node.id.slice('package:'.length), name: focus.node.label, version: data.version }
		: data.origin);
	const counts = $derived(data.overview.counts);
	const troubles = $derived(data.ages.filter((age) => age.state !== 'ok'));
	const allNodes = $derived(data.overview.regions.flatMap((r) => r.nodes));
	/** An address of this page. What is not named stays out, except the filter and the view. */
	function address({ at = '', q = '', version = '', filter = data.filter, drawing = data.drawing } = {}) {
		const query = new URLSearchParams();
		if (at) query.set('at', at);
		if (version) query.set('version', version);
		if (at && !at.startsWith('package:') && origin) {
			query.set('from', origin.id);
			if (origin.version) query.set('fromVersion', origin.version);
		}
		if (filter) query.set('filter', filter);
		if (drawing) query.set('view', 'drawing');
		if (q) query.set('q', q);
		const text = query.toString();
		return text ? `/map?${text}` : '/map';
	}
	const href = (node: MapNode) => address({ at: node.id });
	const filterHref = (filter: string) => address({ at: data.at, q: data.search, filter });

	const FILTER_TESTS: Record<string, (n: OverviewNode) => boolean> = {
		urgent: (n) => n.urgent,
		findings: (n) => n.findings > 0,
		updates: (n) => n.updates > 0 || n.decisions > 0,
		undecided: (n) => n.kind === 'technology' && (!n.verdict || n.proposed),
		adopt: (n) => n.verdict === 'adopt',
		trial: (n) => n.verdict === 'trial',
		assess: (n) => n.verdict === 'assess',
		hold: (n) => n.verdict === 'hold'
	};
	const filterOptions = $derived(
		[
			{ value: '', label: 'All', count: allNodes.length },
			{ value: 'urgent', label: 'Urgent', count: allNodes.filter(FILTER_TESTS.urgent!).length },
			{ value: 'findings', label: 'Findings', count: allNodes.filter(FILTER_TESTS.findings!).length },
			{ value: 'updates', label: 'Updates & decisions', count: allNodes.filter(FILTER_TESTS.updates!).length },
			{ value: 'undecided', label: 'To confirm', count: allNodes.filter(FILTER_TESTS.undecided!).length },
			{ value: 'adopt', label: 'Adopt', count: allNodes.filter(FILTER_TESTS.adopt!).length },
			{ value: 'trial', label: 'Trial', count: allNodes.filter(FILTER_TESTS.trial!).length },
			{ value: 'assess', label: 'Assess', count: allNodes.filter(FILTER_TESTS.assess!).length },
			{ value: 'hold', label: 'Hold', count: allNodes.filter(FILTER_TESTS.hold!).length }
		].filter((opt) => opt.value === '' || opt.count > 0 || opt.value === data.filter)
	);
	/** With a filter, only the groups that have a match, and only their matches. */
	const regions = $derived.by(() => {
		const test = data.filter ? FILTER_TESTS[data.filter] : undefined;
		if (!test) return data.overview.regions;
		return data.overview.regions.map((r) => ({ ...r, nodes: r.nodes.filter(test) })).filter((r) => r.nodes.length);
	});
	const parts = $derived(
		([['projects', 'Projects'], ['tools', 'Built with']] as const)
			.map(([kind, title]) => ({ kind, title, groups: regions.filter((r) => r.kind === kind) }))
			.filter((part) => part.groups.length)
	);
	const keyOf = (region: Region) => `${region.kind} ${region.title}`;
	function toggled(region: Region, now: boolean) {
		// A filter opens every group, and that is not a choice of the owner.
		if (data.filter) return;
		const others = open.filter((key) => key !== keyOf(region));
		open = now ? [...others, keyOf(region)] : others;
	}
	/** The groups that stay open while somebody looks at one entry and comes back. */
	let open = $state<string[]>([]);
	const PREVIEW = 4;
	const urgentIn = (region: Region) => region.nodes.filter((n) => n.urgent).length;
	const useOf = (node: OverviewNode) =>
		node.kind === 'technology' && node.uses ? `in ${counted(node.uses, 'project')}` : '';

	const sides = $derived({
		left: focus?.groups.filter((g) => g.side === 'left') ?? [],
		right: focus?.groups.filter((g) => g.side === 'right') ?? []
	});
	/** The drawing dims what the filter leaves out. */
	const matched = $derived.by(() => {
		const test = data.filter ? FILTER_TESTS[data.filter] : undefined;
		return test ? new Set(allNodes.filter(test).map((n) => n.id)) : null;
	});
	const PROBLEMS = 5;
	const NAMES = 12;

	let form: HTMLFormElement;
	const PAUSE = 180;
	let timer: ReturnType<typeof setTimeout> | undefined;
	$effect(() => () => clearTimeout(timer));
	function search(event: Event) {
		event.preventDefault();
		clearTimeout(timer);
		if (event.type === 'submit') apply(true);
		else timer = setTimeout(apply, PAUSE, false);
	}
	function apply(sent = false) {
		const text = String(new FormData(form).get('q') ?? '');
		const first = data.results.nodes[0];
		if (sent && first && text.trim() === data.search) goto(href(first));
		else goto(address({ at: data.at, version: data.version, q: text }), { replace: true, reset: false });
	}
</script>

<svelte:head><title>{focus ? `${focus.node.label} · ` : ''}Map · Sjel</title></svelte:head>

{#snippet mark(node: MapNode)}
	{#if node.findings}<span class={['count', { urgent: node.urgent }]}
			>{counted(node.findings, 'finding')}{node.urgent ? ', urgent' : ''}</span
		>{/if}
{/snippet}

{#snippet names(list: Group['nodes'])}
	{#each list as node (node.id)}
		<li>
			<a href={href(node)} data-sveltekit-reset="false">{node.label}</a>
			{#if node.version}<span class="muted small number">{node.version}</span>{/if}
			{#if node.inferred}<span class="muted small">not stated in a note</span>{/if}
			{@render mark(node)}
			{#if node.reports?.length}
				<details class="reports small">
					<summary>Scan details</summary>
					{#each node.reports as report, i (i)}
						<p>{report.advisory} · {report.version} <Severity of={report.severity} /></p>
					{/each}
				</details>
			{/if}
		</li>
	{/each}
{/snippet}

<div class="head" data-wide>
	<ToolsHead heading="Map" />
	<form bind:this={form} role="search" action="/map" oninput={search} onsubmit={search}>
		<label class="visually-hidden" for="map-search">Find a project or tool</label>
		<input
			id="map-search"
			class="input"
			type="search"
			name="q"
			value={data.search}
			placeholder="Find a project or tool"
			autocomplete="off"
			autocapitalize="none"
			spellcheck="false"
			enterkeyhint="go"
		/>
		{#if data.search}
			<ul class="results" role="list" data-sveltekit-reset="false">
				{#each data.results.nodes as node (node.id)}
					<li>
						<a href={href(node)}>
							<span class="name">{node.label}</span>
							<span class="muted small">{node.kind === 'package' ? node.group : node.detail}</span>
						</a>
					</li>
				{/each}
			</ul>
		{/if}
		<p class={['small', 'muted', { 'visually-hidden': !data.search || data.results.count > 0 }]} role="status">
			{#if data.search}{data.results.count
					? counted(data.results.count, 'match', 'matches')
					: 'Nothing has this name.'}{/if}
		</p>
	</form>
</div>

<div class="meta" data-wide>
	{#if !focus}
	<p class="muted small">
		{counted(counts.projects, 'project')}, {counted(counts.technologies, 'technology', 'technologies')},
		{counted(counts.packages, 'package')}{#if counts.decisions}{' · '}<a href="/security">{counted(counts.decisions, 'decision')}</a>{/if}{#if counts.updates}{' · '}<a href="/security#projects">{counted(counts.updates, 'update')}</a>{/if}
	</p>
	{/if}
	{#if data.overview.regions.length || focus}
		<nav class="segments" aria-label="View of the map" data-sveltekit-reset="false">
			<a href={address({ at: data.at, version: data.version, drawing: false })} aria-current={data.drawing ? undefined : 'true'}>Groups</a>
			<a data-sveltekit-reload href={`/explore?tools=1&at=${encodeURIComponent(data.at)}&version=${encodeURIComponent(data.version)}`}>Graph</a>
			<a href={address({ at: data.at, version: data.version, drawing: true })} aria-current={data.drawing ? 'true' : undefined}>Drawing</a>
		</nav>
	{/if}
	{#if data.origin}
		<a class="back small" href={address({ at: `package:${data.origin.id}`, version: data.origin.version })}>
			Back to {data.origin.name}{data.origin.version ? ` · ${data.origin.version}` : ''}
		</a>
	{/if}
	{#if data.packages.length && (!focus || focus.node.findings)}
		<div class="review">
			{#if focus && data.packages.length > 1}
				<select class="input" aria-label="Packages with findings" value={data.at} onchange={(e) => goto(address({ at: e.currentTarget.value }), { reset: false })}>
					{#each data.packages as pkg (pkg.id)}
						<option value={pkg.id}>{pkg.name} · {pkg.kind} · {counted(pkg.findings, 'finding')}{pkg.urgent ? ', urgent' : ''}</option>
					{/each}
				</select>
			{:else if focus}
				<a class="small" href="/security">Security · {counted(focus.node.findings, 'finding')}</a>
			{:else}
				<a class="button" href={address({ at: data.packages[0]!.id, drawing: true })}>Explore {counted(data.packages.length, 'package')} with findings</a>
			{/if}
		</div>
	{/if}
	{#if focus?.versions && focus.versions.length > 5}
		<select class="input release" aria-label="Installed version" value={data.version}
			onchange={(e) => goto(address({ at: data.at, version: e.currentTarget.value }), { reset: false })}>
			<option value="">All versions</option>
			{#each focus.versions as v (v.version)}
				{#if v.version}<option value={v.version}>{v.version} · {counted(v.count, 'place')}</option>{/if}
			{/each}
		</select>
	{:else if focus?.versions && (focus.versions.length > 1 || data.version)}
		<nav class="chips" aria-label="Installed versions" data-sveltekit-reset="false">
			<a class="chip" href={address({ at: data.at, version: '' })} aria-current={data.version ? undefined : 'true'}>All versions</a>
			{#each focus.versions as v (v.version)}
				{#if v.version}
					<a class="chip" href={address({ at: data.at, version: v.version })} aria-current={data.version === v.version ? 'true' : undefined}>
						{v.version} <span class="number">· {counted(v.count, 'place')}</span>
					</a>
				{/if}
			{/each}
		</nav>
	{/if}
	{#if data.version && focus?.versions && !focus.versions.some((v) => v.version === data.version)}
		<p class="notice">No recorded use of this version. <a href={address({ at: data.at })}>All versions</a></p>
	{/if}
	{#if !focus && data.overview.regions.length}
		<nav class="chips" aria-label="Filter the map" data-sveltekit-reset="false">
			{#each filterOptions as opt (opt.value)}
				<a
					class="chip"
					href={filterHref(opt.value)}
					aria-current={data.filter === opt.value ? 'true' : undefined}
				>
					{opt.label} <span class="number">{opt.count}</span>
				</a>
			{/each}
		</nav>
	{/if}
</div>

<DataAges of={troubles} />
{#if data.unknown}
	<p class="notice">The data no longer has this entry. <a href={address({ filter: '' })}>Show the whole map</a></p>
{/if}

{#if data.drawing && (data.overview.regions.length || focus)}
	<div data-wide>
		<MapView regions={data.overview.regions} links={data.overview.links} {focus} {matched} hrefOf={(at) => address({ at })} />
	</div>
{/if}
{#if focus}
	<p class="visually-hidden" role="status">
		{focus.node.label}: {focus.groups.map((g) => `${g.title} ${g.nodes.length}`).join(', ') || 'no connections'}
	</p>
	<div class={['focus', { both: sides.left.length && sides.right.length }]} data-wide>
		<div class="hub">
			{#if !data.drawing}<a class="back" href={address()} data-sveltekit-reset="false">Whole map</a>{/if}
			<div class="panel about">
				<h2>{focus.node.label}</h2>
				{#if focus.node.kind !== 'project'}<p>{focus.node.detail}</p>{/if}
				{#if focus.verdict}<p><Verdict of={focus.verdict} proposed={focus.proposed} /></p>{/if}
				<p><a class="button primary" href={focus.page}>Open the details</a></p>
				{#if focus.facts.length}
					<dl>
						{#each focus.facts as fact (fact.label)}
							<div><dt>{fact.label}</dt><dd>{fact.value}</dd></div>
						{/each}
					</dl>
				{/if}
			</div>
			{#if data.reading.length}
				<section class="panel">
					<h3>Reading</h3>
					<ul class="problems" role="list">
						{#each data.reading as item (item.id)}
							<li>
								<a href={'/reading?at=' + encodeURIComponent(item.id)}>{item.name}</a>
								<span class="muted small">{item.exact ? 'Same repository' : 'Connected · ' + item.kind}</span>
							</li>
						{/each}
					</ul>
				</section>
			{/if}
			{#if focus.decisions.length}
				<section class="panel">
					<h3>{counted(focus.decisions.length, 'open decision')}</h3>
					<ul class="problems" role="list">
						{#each focus.decisions as decision (decision.id)}
							<li>
								<a href="/security">{decision.title}</a>
								{#if decision.urgent}<span class="tag danger">Urgent</span>{/if}
							</li>
						{/each}
					</ul>
				</section>
			{/if}
			{#if focus.updates.length}
				<section class="panel">
					<h3>{counted(focus.updates.length, 'security update')}</h3>
					<ul class="problems" role="list">
						{#each focus.updates.slice(0, PROBLEMS) as update (`${update.package}@${update.latest}`)}
							<li>
								<span>{update.package} <span class="muted small number">{update.current} → {update.latest}</span></span>
								<Severity of={update.severity} />
							</li>
						{/each}
					</ul>
					{#if focus.updates.length > PROBLEMS}
						<p class="small"><a href="/security#projects">See all in Security</a></p>
					{/if}
				</section>
			{/if}
			{#if focus.node.findings}
				<section class="panel">
					<h3>{counted(focus.node.findings, 'open finding')}{focus.node.kind === 'package' ? ' across all versions' : ''}</h3>
					<ul class="problems" role="list">
						{#each focus.problems.slice(0, PROBLEMS) as problem, i (i)}
							<li>
								<span
									>{problem.text}{#if problem.at}&ensp;<span class="muted small">{problem.at}</span
										>{/if}</span
								>
								{#if problem.urgent}<span class="tag danger">Urgent</span>{:else}<Severity
										of={problem.severity}
									/>{/if}
							</li>
						{/each}
					</ul>
					{#if focus.problems.length > PROBLEMS || !focus.problems.length}
						<p class="small"><a href={focus.page}>See all of them</a></p>
					{/if}
				</section>
			{/if}
		</div>
		{#each [sides.left, sides.right] as groups, i (i)}
			{#if groups.length}
				<div class={['side', i ? 'right' : 'left']}>
					{#each groups as group (group.title)}
						<section class="panel">
							<h3>{group.title} <span class="muted number">{group.nodes.length}</span></h3>
							<ul class="names" role="list">{@render names(group.nodes.slice(0, NAMES))}</ul>
							{#if group.nodes.length > NAMES}
								<details>
									<summary>{group.nodes.length - NAMES} more</summary>
									<ul class="names" role="list">{@render names(group.nodes.slice(NAMES))}</ul>
								</details>
							{/if}
						</section>
					{/each}
				</div>
			{/if}
		{/each}
		{#if !focus.groups.length && !data.reading.length}<p class="muted">Nothing is connected to it.</p>{/if}
	</div>
{:else if data.overview.regions.length}
	<div class={['stage', { drawn: data.drawing }]}>
		{#if !data.drawing}
			<div class="parts">
				{#each parts as part (part.kind)}
					<section aria-labelledby="part-{part.kind}">
						<h2 id="part-{part.kind}">{part.title}</h2>
						<div class="groups">
							{#each part.groups as region (region.title)}
								<details
									class="panel group"
									open={Boolean(data.filter) || open.includes(keyOf(region))}
									ontoggle={(event) => toggled(region, event.currentTarget.open)}
								>
									<summary>
										<span class="title">{region.title} <span class="muted number">{region.nodes.length}</span></span>
										{#if urgentIn(region)}<span class="tag danger">{urgentIn(region)} urgent</span>{/if}
										<span class="preview muted small">{someOf(region.nodes.map((n) => n.label), PREVIEW)}</span>
									</summary>
									<ul class="entries" role="list" data-sveltekit-reset="false">
										{#each region.nodes as node (node.id)}
											<li>
												<a class="name" href={href(node)}>{node.label}</a>
												<span class="muted small what">{node.detail}</span>
												<span class="marks small">
													{#if useOf(node)}<span class="muted number">{useOf(node)}</span>{/if}
													{#if node.updates}<span class="count">{counted(node.updates, 'update')}</span>{/if}
													{#if node.decisions}<span class="count">{counted(node.decisions, 'decision')}</span>{/if}
													{@render mark(node)}
													{#if node.verdict}<Verdict of={node.verdict} proposed={node.proposed} />{/if}
												</span>
											</li>
										{/each}
									</ul>
								</details>
							{/each}
						</div>
					</section>
				{/each}
				{#if !regions.length}<p class="empty">Nothing matches this filter. <a href={address({ filter: '' })}>Show everything</a></p>{/if}
			</div>
		{/if}
		<aside>
			{#if data.overview.decisions.length}
				<section class="panel">
					<h2>Needs you <span class="muted number">{data.overview.decisions.length}</span></h2>
					<ul class="problems" role="list">
						{#each data.overview.decisions.slice(0, PROBLEMS) as decision (decision.id)}
							<li>
								<a href="/security">{decision.title}</a>
								{#if decision.urgent}<span class="tag danger">Urgent</span>{/if}
							</li>
						{/each}
					</ul>
					<p class="small"><a href="/security">Open Security</a></p>
				</section>
			{/if}
			<section class="panel">
				<h2>Open findings</h2>
				{#if data.overview.problems.length}
					<ul class="problems" role="list" data-sveltekit-reset="false">
						{#each data.overview.problems.slice(0, PROBLEMS) as node (node.id)}
							<li><a href={href(node)}>{node.label}</a>{@render mark(node)}</li>
						{/each}
					</ul>
					{#if data.overview.problems.length > PROBLEMS}
						<details>
							<summary>{data.overview.problems.length - PROBLEMS} more</summary>
							<ul class="problems" role="list" data-sveltekit-reset="false">
								{#each data.overview.problems.slice(PROBLEMS) as node (node.id)}
									<li><a href={href(node)}>{node.label}</a>{@render mark(node)}</li>
								{/each}
							</ul>
						</details>
					{/if}
				{:else}
					<p class="muted">None in the last scan.</p>
				{/if}
			</section>
		</aside>
	</div>
{:else if !troubles.length}
	<p class="empty">The data has no project and no tool yet.</p>
{/if}

<style>
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: end;
		justify-content: space-between;
		gap: 1rem 2rem;
	}
	.meta {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.625rem;
	}
	.segments, .chip {
		max-width: 100%;
		flex-wrap: wrap;
		white-space: normal;
		overflow-wrap: anywhere;
	}
	.meta > p, .chips {
		flex-basis: 100%;
	}
	.reports {
		flex-basis: 100%;
		overflow-wrap: anywhere;
	}
	.reports summary {
		color: var(--accent);
	}
	.reports p {
		padding-block: 0.375rem;
	}
	.release {
		max-width: 20rem;
	}
	.release,
	.review select {
		border-radius: 2rem;
	}
	.review,
	.review select {
		max-width: 100%;
		min-width: 0;
	}
	.chips {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.chips a {
		text-decoration: none;
	}
	.chips a[aria-current='true'] {
		background: var(--accent);
		border-color: var(--accent);
		color: var(--on-accent);
	}
	.chips a[aria-current='true'] .number {
		color: inherit;
	}
	form {
		position: relative;
		flex: 0 1 22rem;
		min-width: min(100%, 16rem);
	}
	form .input {
		border: 0;
		border-radius: calc(max(var(--target), 2.5rem) / 2);
		background-color: var(--card);
		box-shadow: var(--raise);
	}
	.results {
		position: absolute;
		z-index: 1;
		inset: calc(100% + 0.375rem) 0 auto;
		padding: 0.375rem;
		border-radius: var(--radius);
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	.results:empty {
		display: none;
	}
	.results a {
		display: grid;
		align-content: center;
		min-height: 2.75rem;
		padding: 0.375rem 0.625rem;
		border-radius: var(--radius-small);
		color: var(--text);
		line-height: 1.3;
		text-decoration: none;
	}
	.results a:hover {
		background: var(--fill);
	}
	.results .small {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.stage,
	.parts,
	.hub,
	.side,
	aside {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-content: start;
		gap: 0.75rem;
		min-width: 0;
	}
	.stage {
		gap: 1.75rem 1.25rem;
	}
	.drawn aside {
		grid-template-columns: repeat(auto-fit, minmax(min(19rem, 100%), 1fr));
	}
	.parts {
		gap: 2rem;
	}
	.groups {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(17rem, 100%), 1fr));
		align-items: start;
		gap: 0.75rem;
	}
	.group {
		padding: 0;
	}
	/* An open group takes the whole row, so that its entries have room. */
	.group[open] {
		grid-column: 1 / -1;
	}
	.group > summary {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.25rem 0.625rem;
		padding: 1rem var(--inset);
		border-radius: var(--radius);
		color: var(--text);
		line-height: inherit;
	}
	.group > summary::before {
		margin-right: 0;
		color: var(--muted);
	}
	.title {
		flex: 1;
		font-size: 1.0625rem;
		font-weight: 620;
		letter-spacing: -0.01em;
	}
	.title .muted {
		font-weight: 400;
	}
	.preview {
		flex-basis: 100%;
		padding-left: 1.1875rem;
	}
	.group[open] .preview {
		display: none;
	}
	@media (hover: hover) {
		.group:not([open]) > summary:hover {
			background: var(--fill);
		}
	}
	.entries {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(18rem, 100%), 1fr));
		gap: 0 1.5rem;
		padding: 0 var(--inset) 0.75rem;
	}
	.entries li {
		position: relative;
		display: grid;
		align-content: start;
		gap: 0.125rem;
		padding: 0.75rem 0;
		border-top: 1px solid var(--line);
	}
	/* The whole entry opens its only link. */
	.entries .name::after {
		content: '';
		position: absolute;
		inset: 0 -0.5rem;
		border-radius: var(--radius-small);
	}
	.entries .name {
		color: var(--text);
	}
	.entries .name:focus-visible {
		outline: none;
	}
	.entries .name:focus-visible::after {
		outline: 2px solid var(--accent);
	}
	@media (hover: hover) {
		.entries li:hover .name {
			color: var(--accent);
		}
	}
	.what {
		overflow-wrap: anywhere;
	}
	.marks {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.25rem 0.625rem;
	}
	.focus {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-items: start;
		gap: 0.75rem;
	}
	.back {
		min-width: 0;
		overflow-wrap: anywhere;
		justify-self: start;
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	.about {
		display: grid;
		justify-items: start;
		gap: 0.5rem;
	}
	.about h2 {
		font-size: 1.75rem;
		letter-spacing: -0.03em;
		overflow-wrap: anywhere;
	}
	.about .button {
		margin-block: 0.375rem;
	}
	/* The entry stands between what it works with and what uses it. Short lines join them. */
	@media (width >= 68rem) {
		.focus {
			grid-template-columns: minmax(0, 1.1fr) minmax(0, 1fr);
			gap: 0 2.5rem;
		}
		.focus.both {
			grid-template-columns: minmax(0, 1fr) minmax(0, 1.1fr) minmax(0, 1fr);
		}
		.side {
			margin-top: var(--target);
		}
		.both .left {
			grid-area: 1 / 1;
		}
		.both .hub {
			grid-area: 1 / 2;
		}
		.both .right {
			grid-area: 1 / 3;
		}
		.side > section {
			position: relative;
		}
		.side > section::before {
			content: '';
			position: absolute;
			top: 2rem;
			right: 100%;
			width: 2.5rem;
			height: 2px;
			background: var(--accent);
			opacity: 0.45;
		}
		.both .left > section::before {
			right: auto;
			left: 100%;
		}
	}
	section {
		display: grid;
		gap: 0.5rem;
	}
	h3 .muted {
		font-weight: 400;
	}
	.problems li,
	.names li {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0 0.625rem;
		min-height: 2rem;
	}
	.problems li {
		justify-content: space-between;
	}
	li a {
		overflow-wrap: anywhere;
	}
	@media (pointer: coarse) {
		.problems li,
		.names li {
			min-height: 2.75rem;
		}
		li > a {
			padding-block: 0.625rem;
		}
	}
	.count {
		color: var(--warn);
		font-size: 0.875rem;
	}
	.count.urgent {
		color: var(--danger);
		font-weight: 550;
	}
	dl {
		display: grid;
		gap: 0.75rem;
	}
	dt {
		color: var(--muted);
		font-size: 0.875rem;
	}
	dd {
		overflow-wrap: anywhere;
	}
	summary {
		min-height: var(--target);
		color: var(--accent);
		line-height: var(--target);
		cursor: pointer;
	}
	@media (width >= 68rem) {
		.stage:not(.drawn) {
			grid-template-columns: minmax(0, 1fr) 19rem;
		}
	}
</style>
