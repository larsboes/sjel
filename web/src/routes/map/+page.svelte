<script lang="ts">
	import { goto } from '$app/navigation';
	import type { Group, MapNode, OverviewNode } from '#lib/server/map/map.js';
	import DataAges from '#lib/ui/DataAges.svelte';
	import Severity from '#lib/ui/Severity.svelte';
	import ToolsHead from '#lib/ui/ToolsHead.svelte';
	import { counted } from '#lib/ui/text.js';
	import Verdict from '#lib/ui/Verdict.svelte';
	import MapView from './MapView.svelte';

	let { data } = $props();
	const focus = $derived(data.focus);
	const counts = $derived(data.overview.counts);
	const troubles = $derived(data.ages.filter((age) => age.state !== 'ok'));
	const allNodes = $derived(data.overview.regions.flatMap((r) => r.nodes));
	const href = (node: MapNode) => {
		const query = new URLSearchParams({ at: node.id });
		if (data.filter) query.set('filter', data.filter);
		return `/map?${query}`;
	};
	const filterHref = (value: string) => {
		const query = new URLSearchParams();
		if (data.at) query.set('at', data.at);
		if (data.search) query.set('q', data.search);
		if (value) query.set('filter', value);
		const text = query.toString();
		return text ? `/map?${text}` : '/map';
	};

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
	const matched = $derived.by(() => {
		const test = data.filter ? FILTER_TESTS[data.filter] : undefined;
		if (!test) return null;
		return new Set(allNodes.filter(test).map((n) => n.id));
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
		const query = new URLSearchParams();
		if (data.at) query.set('at', data.at);
		if (data.filter) query.set('filter', data.filter);
		if (text) query.set('q', text);
		const first = data.results.nodes[0];
		if (sent && first && text.trim() === data.search) goto(href(first));
		else goto(`/map?${query}`, { replace: true, reset: false });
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
	<p class="muted small">
		{counted(counts.projects, 'project')}, {counted(counts.technologies, 'technology', 'technologies')},
		{counted(counts.packages, 'package')}{#if counts.decisions}{' · '}<a href="/security">{counted(counts.decisions, 'decision')}</a>{/if}{#if counts.updates}{' · '}<a href="/security#projects">{counted(counts.updates, 'update')}</a>{/if}{focus ? '' : '. A number is how many projects use it.'}
	</p>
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
	<p class="notice">The data no longer has this entry. <a href="/map">Show the whole map</a></p>
{/if}

{#if data.overview.regions.length}
	<div class="stage">
		<MapView regions={data.overview.regions} links={data.overview.links} {focus} {matched} />

		<p class="visually-hidden" role="status">
			{#if focus}{focus.node.label}: {focus.groups
					.map((g) => `${g.title} ${g.nodes.length}`)
					.join(', ') || 'no connections'}{/if}
		</p>
		<aside>
			{#if focus}
				<div class="about">
					<h2>{focus.node.label}</h2>
					{#if focus.node.kind !== 'project'}<p>{focus.node.detail}</p>{/if}
					{#if focus.verdict}<p><Verdict of={focus.verdict} proposed={focus.proposed} /></p>{/if}
					<p><a class="button" href={focus.page}>Open the details</a></p>
				</div>
				{#if focus.decisions.length}
					<section>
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
					<section>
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
					<section>
						<h3>{counted(focus.node.findings, 'open finding')}</h3>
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
				{#if focus.facts.length}
					<dl>
						{#each focus.facts as fact (fact.label)}
							<div><dt>{fact.label}</dt><dd>{fact.value}</dd></div>
						{/each}
					</dl>
				{/if}
				{#each focus.groups as group (group.title)}
					<section>
						<h3>{group.title} <span class="muted number">{group.nodes.length}</span></h3>
						<ul class="names" role="list">{@render names(group.nodes.slice(0, NAMES))}</ul>
						{#if group.nodes.length > NAMES}
							<details>
								<summary>{group.nodes.length - NAMES} more</summary>
								<ul class="names" role="list">{@render names(group.nodes.slice(NAMES))}</ul>
							</details>
						{/if}
					</section>
				{:else}
					<p class="muted">Nothing is connected to it.</p>
				{/each}
			{:else}
				{#if data.overview.decisions.length}
					<section>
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
				<section>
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
				<details class="all">
					<summary>The map as a list</summary>
					{#each data.overview.regions as region (region.kind + region.title)}
						<section>
							<h3>{region.title} <span class="muted number">{region.nodes.length}</span></h3>
							<p data-sveltekit-reset="false">
								{#each region.nodes as node, i (node.id)}{i ? ', ' : ''}<a href={href(node)}
										>{node.label}</a
									>{/each}
							</p>
						</section>
					{/each}
				</details>
			{/if}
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
		display: grid;
		gap: 0.625rem;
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
	.stage {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.75rem;
	}
	aside {
		display: grid;
		align-content: start;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.75rem;
		min-width: 0;
	}
	.about {
		display: grid;
		justify-items: start;
		gap: 0.375rem;
	}
	.about h2 {
		font-size: 1.375rem;
		overflow-wrap: anywhere;
	}
	.about .button {
		margin-top: 0.5rem;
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
	.all section {
		padding-bottom: 1.25rem;
	}
	.all p {
		line-height: 2;
	}
	@media (width >= 68rem) {
		.stage {
			grid-template-columns: minmax(0, 1fr) 17rem;
			gap: 2.25rem;
		}
	}
</style>
