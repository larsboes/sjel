<script lang="ts">
	import { BETWEEN, byArea, isTool, madeFrom, similar, templatesOf, toolsOf, type Affected, type Difference, type Reach, type Survey, type Tool } from './reach.js';
	import type { ExploreNode } from './types.js';

	/** Who uses the selected tool, or what the selected project or template uses. The details show it before the links. */
	let { record, survey, reach, between = $bindable(), partial, href, onselect }: {
		record: ExploreNode;
		survey: Survey;
		/** For a tool: what it reaches with up to `between` other tools on the way. */
		reach?: Reach;
		between: number;
		/** Some packages could not be loaded. */
		partial: boolean;
		/** Where an entry leads in a new tab. */
		href: (id: string) => string;
		/** False when the graph does not have the record. Then the link opens it. */
		onselect: (id: string) => boolean;
	} = $props();

	/** A longer group folds. */
	const FIRST = 8;
	const MOST = 5;
	const uid = $props.id();
	const tools = $derived(isTool(record.kind) ? [] : toolsOf(survey, record.id));
	const areas = $derived(byArea(tools));
	const near = $derived(record.kind === 'project' ? similar(survey, record.id, MOST) : []);
	const origins = $derived(templatesOf(survey, record.id));
	const children = $derived(record.kind === 'template' ? madeFrom(survey, record.id) : []);
	const made = $derived(children.reduce((sum, g) => sum + g.entries.length, 0));
	let open = $state<string[]>([]);
	$effect.pre(() => {
		void record.id;
		open = [];
	});

	const DISTANCE = ['Direct', '1 between', '2 between'];
	const count = (n: number, one: string, more = one + 's') => `${n} ${n === 1 ? one : more}`;
	const partText = ({ label, version }: { label: string; version: string }) => [label, version].filter(Boolean).join(' ');
	/** The packages say more than one version for all of them. */
	const versionText = ({ parts, version }: { parts: Tool['parts']; version: string }) => (parts.length ? parts.map(partText).join(', ') : version);
	const wayText = (a: Affected) => (a.through.length ? `through ${a.through.map((t) => t.label).join(' › ')}` + (a.version ? ` ${a.version}` : '') : versionText(a) || 'Version unknown');
	const toolText = (t: Tool) => [versionText(t), t.node.kind === 'technology' ? t.node.status || 'No verdict' : t.node.status].filter(Boolean).join(' · ');
	const changes = (d: Difference) => [d.added.length && `${d.added.length} added`, d.missing.length && `${d.missing.length} missing`, d.versions.length && `${d.versions.length} version${d.versions.length === 1 ? '' : 's'}`].filter(Boolean).join(' · ') || 'Same tools';

	/** A new tab stays possible. */
	function follow(event: MouseEvent, id: string) {
		if (event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
		if (onselect(id)) event.preventDefault();
	}
</script>

{#snippet entry(node: ExploreNode, text: string, { possible = false, findings = 0, urgent = false } = {})}
	<li class={{ possible }}>
		<a href={href(node.id)} data-sveltekit-reload onclick={(event) => follow(event, node.id)}>
			<span><strong>{node.label}</strong><small>{text}</small></span>
			{#if findings}<span class={['issue', { urgent }]}>{count(findings, 'finding')}</span>{/if}
			<span aria-hidden="true">›</span>
		</a>
	</li>
{/snippet}

{#snippet more(key: string, total: number)}
	{#if total > FIRST}
		<button class="button quiet" aria-expanded={open.includes(key)} onclick={() => (open = open.includes(key) ? open.filter((one) => one !== key) : [...open, key])}>
			{open.includes(key) ? 'Show less' : `Show all ${total}`}<span class="visually-hidden"> in {key}</span>
		</button>
	{/if}
{/snippet}

{#snippet area({ title, entries }: { title: string; entries: Tool[] })}
	{const found = $derived(entries.reduce((sum, t) => sum + t.findings.length, 0))}
	<details name="{uid}-areas">
		<summary><span>{title}</span>{#if found}<span class="issue">{count(found, 'finding')}</span>{/if}<span class="number muted">{entries.length}</span></summary>
		<ul>{#each entries as t (t.node.id)}{@render entry(t.node, toolText(t), { findings: t.findings.length, urgent: t.findings.some((f) => f.urgent) })}{/each}</ul>
	</details>
{/snippet}

{#snippet differs(d: Difference)}
	{#if !d.known}
		<p class="note small muted">The inventory has no tools to compare.</p>
	{:else if !d.added.length && !d.missing.length && !d.versions.length}
		<p class="note small muted">Same tools</p>
	{:else}
		<details class="differs">
			<summary><span>{changes(d)}</span><span class="small muted">{d.same} the same</span></summary>
			{#each [['Added in the project', d.added], ['Only in the template', d.missing]] as const as [title, list]}
				{#if list.length}
					<p class="small muted">{title}</p>
					<ul>{#each list as t (t.node.id)}{@render entry(t.node, toolText(t))}{/each}</ul>
				{/if}
			{/each}
			{#if d.versions.length}
				<p class="small muted">Version differs</p>
				<ul>{#each d.versions as v (v.node.id)}{@render entry(v.node, `${v.project} (template ${v.template})`)}{/each}</ul>
			{/if}
		</details>
	{/if}
{/snippet}

{#if reach}
	<section aria-labelledby="{uid}-used">
		<h3 id="{uid}-used">Used in</h3>
		<p class="small muted" role="status">
			{reach.direct ? `${count(reach.direct, 'place')} directly` : 'Nothing uses it directly'}{reach.possible ? `, ${reach.possible} possibly through another tool` : ''}
		</p>
		<div class="segments" role="radiogroup" aria-label="Tools between">
			{#each BETWEEN as n}<label><input type="radio" name="{uid}-between" value={n} bind:group={between} />{DISTANCE[n]}</label>{/each}
		</div>
		{#each reach.groups as { title, entries } (title)}
			<h4>{title} <span class="number muted">{entries.length}</span></h4>
			<ul>{#each open.includes(title) ? entries : entries.slice(0, FIRST) as a (a.node.id)}{@render entry(a.node, a.node.kind === 'template' && !a.through.length ? 'Uses it' : wayText(a), { possible: a.through.length > 0 })}{/each}</ul>
			{@render more(title, entries.length)}
		{/each}
		{#if reach.beyond}<p class="small muted">{reach.beyond} more with {between === BETWEEN.at(-1) ? 'another tool between. The search ends here.' : 'one more tool between'}</p>{/if}
	</section>
{:else}
	{#if record.kind === 'template'}
		{#if record.unknown?.length}<p class="small warn">Not in the inventory: {record.unknown.join(', ')}. Check the names in the list of templates.</p>{/if}
		<section aria-labelledby="{uid}-made">
			<h3 id="{uid}-made">Made from it · {made}</h3>
			{#each children as { title, entries } (title)}
				<h4>{title} <span class="number muted">{entries.length}</span></h4>
				{#each entries as d (d.node.id)}<ul>{@render entry(d.node, d.node.detail)}</ul>{@render differs(d)}{/each}
			{:else}<p class="small muted">The list names no project.</p>{/each}
		</section>
	{:else if origins.length}
		<section aria-labelledby="{uid}-origin">
			<h3 id="{uid}-origin">Made from</h3>
			{#each origins as d (d.template.id)}<ul>{@render entry(d.template, d.template.detail)}</ul>{@render differs(d)}{/each}
		</section>
	{/if}
	<section aria-labelledby="{uid}-tools">
		<h3 id="{uid}-tools">Tools · {tools.length}</h3>
		{#each areas as one (one.title)}{@render area(one)}{:else}<p class="small muted">The inventory has none.</p>{/each}
	</section>
	{#if near.length}
		<section aria-labelledby="{uid}-near">
			<h3 id="{uid}-near">Most similar projects</h3>
			<ul>{#each near as { node, shared } (node.id)}{@render entry(node, `${shared} of ${count(tools.length, 'tool')} shared · ${node.group}`)}{/each}</ul>
		</section>
	{/if}
{/if}
{#if partial}<p class="small warn" role="status">Some packages did not load, so this can be incomplete.</p>{/if}

<style>
	h3 {
		border-top: 1px solid var(--line);
		margin-top: 1rem;
		padding-top: 1rem;
		font-size: 0.95rem;
	}
	h4 {
		margin: 0.875rem 0 0;
		font-size: 0.875rem;
		font-weight: 620;
	}
	.segments {
		display: flex;
		margin-top: 0.625rem;
	}
	.segments label {
		flex: 1;
		justify-content: center;
		padding: 0 0.375rem;
		font-size: 0.875rem;
		white-space: nowrap;
	}
	li {
		display: flex;
		align-items: center;
		gap: 0.55rem;
	}
	/* The same line as beside the links: solid for what the inventory says, dotted for what is only possible. */
	li::before {
		content: '';
		flex: none;
		align-self: stretch;
		width: 0;
		margin: 0.5rem 0;
		border-left: 2.5px solid color-mix(in oklab, var(--accent) 70%, transparent);
		border-radius: 2px;
	}
	li.possible::before {
		border-left-style: dotted;
	}
	a {
		display: flex;
		flex: 1;
		align-items: center;
		gap: 0.55rem;
		min-width: 0;
		min-height: var(--target);
		padding: 0.375rem 0.35rem;
		border-radius: 0.9rem;
		color: inherit;
		text-decoration: none;
		overflow-wrap: anywhere;
	}
	a:hover {
		background: var(--fill);
	}
	a > :first-child {
		flex: 1;
		min-width: 0;
	}
	a :is(strong, small) {
		display: block;
	}
	strong {
		font-weight: 600;
	}
	small {
		color: var(--muted);
		font-size: 0.82rem;
	}
	.issue {
		color: var(--warn);
		font-size: 0.8rem;
	}
	.issue.urgent {
		color: var(--danger);
	}
	.warn {
		margin-top: 0.75rem;
		color: var(--warn);
	}
	summary {
		display: flex;
		align-items: center;
		gap: 0.55rem;
		min-height: var(--target);
		padding: 0 0.35rem;
		border-radius: 0.9rem;
		font-size: 0.9375rem;
		cursor: pointer;
	}
	summary > span:first-of-type {
		flex: 1;
		min-width: 0;
	}
	summary:hover {
		background: var(--fill);
	}
	details > :is(ul, p),
	.note {
		margin-left: 1.25rem;
	}
	.note {
		padding: 0 0.35rem 0.375rem;
	}
</style>
