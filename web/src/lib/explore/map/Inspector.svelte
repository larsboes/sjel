<script lang="ts">
	import type { Snippet } from 'svelte';
	import Actions from '../Actions.svelte';
	import type { Links } from '../edits.svelte.js';
	import LocalFilm from '../LocalFilm.svelte';
	import { CLIENTS, clientIn, clientPage } from '../folders.js';
	import { neighbours } from '../journey.js';
	import type { Offered } from '../offers.js';
	import { connections, type Relation } from '../relations.js';
	import type { ExploreLink, ExploreNode, Suggestion } from '../types.js';
	import { isSure } from './connect.js';
	import { isApproximate } from './layers.js';

	let { nodes, links, suggestions = [], selected, path = [], people = false, busy = false, trail = [], indexed = '', overview = '', address = (node) => node.href, offered, told, onselect, onback, onclose, onconnect, onact, onfindpath, extra, children }: {
		nodes: ExploreNode[];
		links: ExploreLink[];
		suggestions?: Suggestion[];
		selected: string;
		/** The records from the start to the end of a path that was looked for. */
		path?: string[];
		people?: boolean;
		busy?: boolean;
		/** The names of the records on the way here. Back goes to the last one. */
		trail?: string[];
		/** When the film index was made. */
		indexed?: string;
		/** The word at the top without a record. */
		overview?: string;
		address?: (node: ExploreNode) => string | undefined;
		/** What the model allows for each kind of record. */
		offered: Offered;
		onselect: (id: string) => void;
		onback: () => void;
		onclose?: () => void;
		onconnect: (from: string, to: string, relation: Relation, active: boolean) => void;
		onact: Links['act'];
		/** Optional callback to open or clear the path tracer from any Explore lens. */
		onfindpath?: () => void;
		/** More about the record, before its links. */
		extra?: Snippet;
		/** The links that `extra` says already. */
		told?: ReadonlySet<Relation>;
		/** What stands here without a record. */
		children?: Snippet;
	} = $props();

	/** More links than this fold, such as the packing list of a trip. */
	const FIRST = 14;
	const byId = $derived(new Map(nodes.map((node) => [node.id, node])));
	const record = $derived(byId.get(selected));
	const rank = ({ relation, order }: ExploreLink) => (relation === 'film' ? -2 : relation === 'companion' || relation === 'meeting' ? -1 : (order ?? (relation === 'packing' ? Infinity : 1e6)));
	const adjacent = $derived(neighbours(links, selected).filter(({ id, edge }) => byId.has(id) && !told?.has(edge.relation)).sort((a, b) => rank(a.edge) - rank(b.edge) || 0));
	const proposed = $derived(
		suggestions.flatMap((one) => {
			const node = byId.get(one.from === selected ? one.to : one.to === selected ? one.from : '');
			return node ? [{ ...one, node }] : [];
		})
	);
	const available = $derived(connections.filter((one) => (one.from === record?.kind || one.to === record?.kind) && (people || (one.from !== 'person' && one.to !== 'person'))));
	let linking = $state(false);
	/** An action shows its preview, with the button that saves it. */
	let acting = $state(false);
	let action = $state(0);
	let target = $state('');
	let all = $state(false);
	$effect.pre(() => {
		void selected;
		[linking, acting, action, target, all] = [false, false, 0, '', false];
	});
	const rule = $derived(available[action]);
	const forward = $derived(rule?.from === record?.kind);
	const wanted = $derived(forward ? rule?.to : rule?.from);
	const choices = $derived(linking ? nodes.filter((node) => node.id !== selected && node.kind === wanted).sort((a, b) => a.label.localeCompare(b.label)) : []);
	function confirm() {
		if (!target || !rule) return;
		onconnect(forward ? selected : target, forward ? target : selected, rule.relation, true);
		linking = false;
	}
	/** Why the two belong together, and who says so. */
	const reason = (edge: ExploreLink) => [edge.from === selected ? '→' : '←', edge.label, edge.day].filter(Boolean).join(' · ').replace(' · ', ' ');
	const origin = (edge: ExploreLink) => (edge.inferred ? 'Suggested' : isSure(edge) ? (edge.source ?? 'Record') : `Found · ${edge.source ?? 'by its name'}`);
	/** Only these kinds can stand on a map. */
	const lost = (node: ExploreNode) => ['place', 'event'].includes(node.kind) && node.lat === undefined;
</script>

{#snippet row(node: ExploreNode, description: string, more = '')}
	<button class="row" onclick={() => onselect(node.id)}>
		<span><strong>{node.label}</strong><small>{description}</small>{#if more}<small class="origin">{more}</small>{/if}</span>
		{#if lost(node)}<span class="tag">No position</span>{/if}
		{#if node.findings}<span class="issue">{node.findings} {node.findings === 1 ? 'finding' : 'findings'}</span>{/if}
		<span aria-hidden="true">›</span>
	</button>
{/snippet}

<div class="heading">
	<nav class="small" aria-label="The way here">
		{#if trail.length}<button class="button quiet" onclick={onback}>‹ Back</button>{/if}
		<span class="kind">{record?.kind ?? overview}</span>
	</nav>
	{#if onclose}<button class="button icon" aria-label="Close the details" onclick={onclose}><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg></button>{/if}
</div>
{#if trail.length > 1 || (trail.length && record)}
	<p class="trail small muted">{#each [...trail.slice(-3), record?.label ?? overview] as step, i}{#if i}<span aria-hidden="true"> › </span>{/if}<span>{step}</span>{/each}</p>
{/if}
{#if record}
	<h2>{record.label}</h2>
	<p class="muted">{record.detail}</p>
	{#if record.kind === 'project' && record.group === CLIENTS}{const client = $derived(clientIn(record.id.slice('project:'.length)))}<p class="small">Client <a href={clientPage(client)} data-sveltekit-reload>{client}</a></p>{/if}
	{#if isApproximate(record)}<p><span class="tag">Approximate</span></p>{/if}
	{#if record.kind === 'destination' && !record.id.startsWith('destination:film-area-')}
		<p class="muted small">Approximate location from <a href="https://www.geonames.org/" rel="noreferrer">GeoNames</a> and CountryInfo.</p>
	{/if}
	{#if record.kind === 'film' && indexed}<p class="muted small">Indexed {indexed.slice(0, 10)}</p>{/if}
	{#if lost(record)}<p class="small">No position yet. Open the {record.kind} to add one.</p>{/if}
	{#if record.findings}<p>{record.findings} {record.findings === 1 ? 'finding' : 'findings'} across versions</p>{/if}
	{#key record.id}
		<Actions {record} {nodes} {links} {offered} {busy} {onact} bind:open={acting} more={[
			...(available.length ? [{ id: 'link', label: 'Add link', expanded: linking, run: () => (linking = !linking) }] : []),
			...(onfindpath ? [{ id: 'path', label: path.length ? 'End path' : 'Trace path', expanded: path.length > 0, run: onfindpath }] : [])
		]}>
			{#snippet lead()}
				{#if record.href}
					<a class={['button', { primary: !acting && !linking }]} href={address(record)} data-sveltekit-reload>{record.kind === 'scan' && record.detail === 'Gaussian splat' ? 'Walk inside' : 'Open ' + record.kind}</a>
				{/if}
			{/snippet}
		</Actions>
	{/key}
	{#if linking}
		<div class="editor">
			<select aria-label="Relationship" class="input" bind:value={action} onchange={() => (target = '')}>
				{#each available as one, i}<option value={i}>{one.from} → {one.to} · {one.label}</option>{/each}
			</select>
			<select aria-label="Link to" class="input" bind:value={target}>
				<option value="">Choose a {wanted}</option>
				{#each choices as node (node.id)}<option value={node.id}>{node.label} {node.start ?? ''}</option>{/each}
			</select>
			<div class="decide">
				<button class="button primary" disabled={!target || busy} onclick={confirm}>Confirm link</button>
				<button class="button quiet" onclick={() => (linking = false)}>Cancel</button>
			</div>
		</div>
	{/if}
	{#if record.kind === 'film'}{#key record.id}<LocalFilm />{/key}{/if}
	{#if ['trip', 'place', 'event', 'film'].includes(record.kind)}
		<p class="small"><a href="/journal?q={encodeURIComponent(record.label)}" data-sveltekit-reload>Search journal</a></p>
	{/if}
	{@render extra?.()}
	{#if path.length}
		<h3>How they connect</h3>
		{#each path as id, i}
			{const previous = $derived(path[i - 1])}
			{const step = $derived(links.find((edge) => (edge.from === id && edge.to === previous) || (edge.to === id && edge.from === previous)))}
			{@render row(byId.get(id)!, step ? (step.from === id ? '← ' : '→ ') + step.label : 'Start')}
		{/each}
	{:else if adjacent.length || !told}
		<h3>{told ? 'Other connections' : 'Connections'} · {adjacent.length}</h3>
		{#each all ? adjacent : adjacent.slice(0, FIRST) as { edge, id }}
			<div class={['link', { open: !isSure(edge) }]}>
				{@render row(byId.get(id)!, reason(edge), origin(edge))}
				{#if edge.source === 'Confirmed'}
					<button class="button quiet" disabled={busy} aria-label={'Remove link to ' + byId.get(id)?.label} onclick={() => onconnect(edge.from, edge.to, edge.relation, false)}>Remove</button>
				{/if}
			</div>
		{:else}<p class="muted small">No links in this view.</p>{/each}
		{#if adjacent.length > FIRST}<button class="button quiet" onclick={() => (all = !all)}>{all ? 'Show less' : `Show all ${adjacent.length}`}</button>{/if}
	{/if}
	{#if proposed.length}
		<h3>Possible links · check first</h3>
		{#each proposed as { node, reason: why, from, to, relation }}
			<div class="link open">
				<button class="row" disabled={busy} onclick={() => onconnect(from, to, relation, true)}>
					<span>Confirm link to {node.label}{node.start ? ' · ' + node.start : ''}<small>{why}</small></span>
				</button>
			</div>
		{/each}
	{/if}
{:else}
	{@render children?.()}
{/if}

<style>
	.heading,
	.heading nav,
	.link {
		display: flex;
		align-items: center;
		gap: 0.55rem;
	}
	.heading {
		justify-content: space-between;
		min-height: 2rem;
	}
	.heading nav {
		min-width: 0;
		gap: 0.25rem;
	}
	.heading nav .button {
		margin-left: -0.6rem;
		padding: 0 0.6rem;
	}
	.kind {
		color: var(--accent);
		font-weight: 620;
		text-transform: capitalize;
	}
	.trail {
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.trail span:last-child {
		color: var(--text);
	}
	h2 {
		font-size: 1.52rem;
		letter-spacing: -0.035em;
		margin: 0.2rem 0;
		overflow-wrap: anywhere;
	}
	h3 {
		border-top: 1px solid var(--line);
		margin-top: 1rem;
		padding-top: 1rem;
		font-size: 0.95rem;
	}
	.editor {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.8rem;
		margin: 0.8rem 0;
	}
	.decide {
		display: flex;
		gap: 0.375rem;
	}
	/* The same line as on the map: solid for a record, dotted for what the app worked out. */
	.link::before {
		content: '';
		flex: none;
		align-self: stretch;
		width: 0;
		margin: 0.6rem 0;
		border-left: 2.5px solid color-mix(in oklab, var(--accent) 70%, transparent);
		border-radius: 2px;
	}
	.link.open::before {
		border-left-style: dotted;
	}
	.link > .row {
		flex: 1;
	}
	.row {
		display: flex;
		flex-wrap: nowrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.55rem;
		width: 100%;
		min-width: 0;
		min-height: 44px;
		padding: 0.5rem 0.35rem;
		border: 0;
		border-radius: 0.9rem;
		background: transparent;
		color: inherit;
		text-align: left;
		overflow-wrap: anywhere;
		cursor: pointer;
	}
	.row > :first-child {
		flex: 1;
	}
	.row :is(strong, small) {
		display: block;
	}
	.row strong {
		font-weight: 600;
	}
	.row small {
		font-size: 0.82rem;
		color: var(--muted);
	}
	.row .origin {
		opacity: 0.8;
		font-size: 0.76rem;
	}
	.row:hover {
		background: var(--fill);
	}
	.issue {
		font-size: 0.8rem;
		color: var(--danger);
	}
</style>
