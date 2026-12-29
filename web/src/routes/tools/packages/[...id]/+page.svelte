<script lang="ts">
	import DataAges from '#lib/ui/DataAges.svelte';
	import Severity from '#lib/ui/Severity.svelte';
	import Verdict from '#lib/ui/Verdict.svelte';
	import { counted, someOf } from '#lib/ui/text.js';

	let { data } = $props();
	const p = $derived(data.package);
	const map = $derived(`/map?view=drawing&at=${encodeURIComponent(`package:${p.id}`)}`);
	/** Findings that the scan counts without a place. */
	const unplaced = $derived(p.found - p.findings.length);
	const nothing = $derived(!p.found && !p.updates.length && !p.homebrew?.latest);
	const why = $derived.by(() => {
		if (p.technology?.because) return p.technology.because;
		const uses = p.projects ? `${counted(p.projects, 'project')} ${p.projects === 1 ? 'uses' : 'use'} it.` : '';
		if (p.byName) return `Installed by name with Homebrew. ${uses || 'No recorded project uses it.'}`;
		return uses || 'No reason is recorded.';
	});
</script>

<svelte:head><title>{p.name} · Packages · Sjel</title></svelte:head>

{#snippet place(name: string)}
	{#if data.pages[name]}<a href={data.pages[name]}>{name}</a>{:else}{name}{/if}
{/snippet}

<div class="block">
	<p class="small"><a href="/tools/packages">Packages</a> · {p.kind}</p>
	<h1>{p.name}</h1>
	{#if p.description}<p>{p.description}</p>{/if}
	<p class="small">
		<a href={map}>Show on the map</a>
		{#if p.repository}· <a href="https://github.com/{p.repository}" rel="noreferrer">{p.repository}</a>{/if}
	</p>
	<DataAges of={[data.age, data.scan, ...(p.homebrew ? [data.mac] : [])]} />
</div>

<section class="block">
	<h2>What to do</h2>
	{#if nothing}
		<p class="empty">
			No finding or update is recorded.{#if p.homebrew && !p.homebrew.checked}{' '}The Mac did not ask Homebrew for updates.{/if}
		</p>
	{:else}
		<ul class="rows" role="list">
			{#if p.homebrew?.latest}
				<li class="row">
					<span>Update with Homebrew <span class="muted small number">{p.homebrew.current} → {p.homebrew.latest}</span></span>
					<span class="facts"><a href="/mac">Open Mac</a></span>
				</li>
			{/if}
			{#each p.updates as update (`${update.at} ${update.current} ${update.latest}`)}
				<li class="row">
					<span>
						Update in {@render place(update.at)}
						<span class="muted small number">{update.current} → {update.latest}</span>
						{#if update.reason}<span class="muted small line">{update.reason}</span>{/if}
					</span>
					<span class="facts"><span>{update.route}</span><Severity of={update.severity} /></span>
				</li>
			{/each}
			{#each p.findings as finding, i (i)}
				<li class="row">
					<span>
						{#if finding.url}<a href={finding.url} rel="noreferrer">{finding.vuln}</a>{:else}{finding.vuln}{/if}
						<span class="muted small line">
							{@render place(finding.at)} · {finding.version}{finding.fixedIn.length ? `, fixed in ${someOf(finding.fixedIn)}` : ', no fixed version yet'}
						</span>
					</span>
					<span class="facts">
						{#if finding.urgent}<span class="tag danger">Urgent</span>{/if}
						<Severity of={finding.severity} />
					</span>
				</li>
			{/each}
			{#if unplaced > 0}
				<li class="row">
					<span>{counted(unplaced, 'finding')} without a recorded place{#if p.urgent && !p.findings.length}{' '}<span class="tag danger">{p.urgent} urgent</span>{/if}</span>
					<span class="facts"><a href="/security">Open Security</a></span>
				</li>
			{/if}
		</ul>
	{/if}
</section>

<section class="block">
	<h2>Why it is here</h2>
	<p>{why}</p>
	{#if p.technology}
		<p>
			Part of <a href="/tools/technology/{encodeURIComponent(p.technology.name)}">{p.technology.name}</a>: {p.technology.use}
			<Verdict of={p.technology.verdict} proposed={p.technology.proposed} />
		</p>
	{:else if p.verdict}<p><Verdict of={p.verdict} /></p>{/if}
</section>

<section class="block">
	<h2>Where it is</h2>
	{#if p.versions.length}
		<ul class="rows" role="list">
			{#each p.versions as group (group.version)}
				<li class="row version">
					<span class="number">{group.version || 'Version unknown'}</span>
					<span>{#each group.places as name, i (name)}{i ? ', ' : ''}{@render place(name)}{/each}</span>
				</li>
			{/each}
		</ul>
	{:else}<p class="empty">No use is recorded.</p>{/if}
</section>

<style>
	.line {
		display: block;
	}
	.version {
		display: grid;
		grid-template-columns: minmax(6rem, 12rem) minmax(0, 1fr);
		gap: 1rem;
		justify-content: start;
		overflow-wrap: anywhere;
	}
</style>
