<script lang="ts">
	import DataAge from '#lib/ui/DataAge.svelte';
	import OntologyTrail from '#lib/ui/OntologyTrail.svelte';
	import Severity from '#lib/ui/Severity.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { someOf } from '#lib/ui/text.js';

	let { data } = $props();
	const t = $derived(data.technology);
	const FINDINGS = 10;
	const facts = $derived(
		[
			['Where', t.where],
			['Installed', t.installed],
			['Packages', t.packages.join(', ')],
			['Note in the vault', t.note]
		].filter(([, value]) => value)
	);
</script>

{#snippet references(list: typeof t.insteadOf)}
	{#each list as { name, inferred, known }, i (name)}{i ? ', ' : ''}{#if known}<a
				href="/tools/technology/{encodeURIComponent(name)}">{name}</a
			>{:else}{name}{/if}{inferred ? ' (inferred)' : ''}{/each}
{/snippet}

{#snippet findings(list: typeof t.findings)}
	<ul class="rows" role="list">
		{#each list as finding, i (i)}
			<li class="row">
				<span>
					{#if finding.url}<a href={finding.url} rel="noreferrer">{finding.vuln}</a
						>{:else}{finding.vuln}{/if}
					<span class="muted small"
						>{finding.package} {finding.version}{finding.fixedIn.length ? `, fixed in ${someOf(finding.fixedIn)}` : ''} · {finding.target}</span
					>
				</span>
				<span class="facts">
					{#if finding.urgent}<span class="tag danger">Urgent</span>{/if}
					<Severity of={finding.severity} />
				</span>
			</li>
		{/each}
	</ul>
{/snippet}

<svelte:head><title>{t.name} · Tools · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/tools">Technologies</a> · {t.area}</p>
	<h1>{t.name}</h1>
	<p>{t.use} <Verdict of={t.verdict} proposed={t.proposed} /></p>
	<p class="small">
		<a href="/map?at={encodeURIComponent(`technology:${t.name}`)}">Show on the map</a>{#if t.findings.length} · <a href="/security">Open Security</a>{/if}
	</p>
	<DataAge of={data.age} />
</div>

<OntologyTrail context={data.ontology} />

<dl class="rows">
	{#if t.because}
		<div>
			<dt>Because</dt>
			<dd>{t.because}</dd>
		</div>
	{/if}
	{#if t.insteadOf.length}
		<div>
			<dt>Instead of</dt>
			<dd>{@render references(t.insteadOf)}</dd>
		</div>
	{/if}
	{#if t.connectsTo.length}
		<div>
			<dt>Connects to</dt>
			<dd>{@render references(t.connectsTo)}</dd>
		</div>
	{/if}
	{#each facts as [label, value] (label)}
		<div>
			<dt>{label}</dt>
			<dd>{value}</dd>
		</div>
	{/each}
	{#if t.links.length}
		<div>
			<dt>Links</dt>
			<dd>
				{#each t.links as link (link)}<a class="link" href={link} rel="noreferrer"
						>{link.replace(/^https?:\/\/(www\.)?/, '')}</a
					>{/each}
			</dd>
		</div>
	{/if}
</dl>

{#if t.projects.length}
	<section class="block">
		<h2>Projects <span class="count">{t.projects.length}</span></h2>
		<ul class="rows" role="list">
			{#each t.projects as project (project.name)}
				<li class="row opens">
					<a class="name" href="/projects/{project.name}">{project.name}</a>
					<span class="muted small">{project.uses.join(', ')}</span>
				</li>
			{/each}
		</ul>
	</section>
{/if}

{#if t.findings.length}
	<section class="block">
		<h2>Findings <span class="count">{t.findings.length}</span></h2>
		{@render findings(t.findings.slice(0, FINDINGS))}
		{#if t.findings.length > FINDINGS}
			<details>
				<summary>{t.findings.length - FINDINGS} more findings</summary>
				{@render findings(t.findings.slice(FINDINGS))}
			</details>
		{/if}
	</section>
{/if}

<style>
	dl > div {
		display: grid;
		grid-template-columns: minmax(0, 9rem) minmax(0, 1fr);
		gap: 0 1rem;
	}
	dt {
		color: var(--muted);
	}
	dd {
		overflow-wrap: anywhere;
	}
	.link {
		display: block;
	}
	summary {
		min-height: var(--target);
		line-height: var(--target);
		color: var(--accent);
		cursor: pointer;
	}
	@media (width < 32rem) {
		dl > div {
			grid-template-columns: minmax(0, 1fr);
		}
		dt {
			font-size: 0.875rem;
		}
	}
</style>
