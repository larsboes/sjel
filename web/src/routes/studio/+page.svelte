<script lang="ts">
	import NoteText from '#lib/note/NoteText.svelte';
	import type { Span } from '#lib/note/note.js';
	import DataAge from '#lib/ui/DataAge.svelte';
	import Lead from '#lib/ui/Lead.svelte';

	let { data } = $props();
	const studio = $derived(data.studio);
	/** The first step that is not done. */
	const now = $derived(studio?.steps.find(({ done }) => !done));
	const list = new Intl.ListFormat('en-GB');
</script>

<svelte:head><title>Studio · Sjel</title></svelte:head>

{#snippet inline(spans: Span[])}{#each spans as { text, href }, i (i)}{#if href}<a {href}>{text}</a>{:else}{text}{/if}{/each}{/snippet}

<div class="block">
	<h1>Studio</h1>
	{#if data.age.state !== 'ok'}<DataAge of={data.age} />{/if}
</div>

{#if studio}
	{#if studio.next}<Lead href="#step-{now?.number ?? 1}" src={studio.pictures[0]?.src} picture="" above="Next" title={studio.next} />{/if}

	<section class="block" aria-labelledby="steps">
		<h2 id="steps">Steps</h2>
		<ol class="rows" role="list">
			{#each studio.steps as { number, text, done, waits, holds } (number)}
				<li class={['step', { done, now: number === now?.number }]} id="step-{number}" aria-current={number === now?.number ? 'step' : undefined}>
					<span class="mark number" aria-hidden="true">{done ? '✓' : number}</span>
					<div>
						<p class="name">{#if done}<span class="visually-hidden">Done: </span>{/if}{@render inline(text)}</p>
						{#if !done}
							<p class="small muted">{#if waits.length}Waits for {@render inline(waits)}{:else}Waits for no other step{/if}</p>
							{#if holds.length}<p class="small muted">Holds up step {list.format(holds.map(String))}</p>{/if}
						{/if}
					</div>
				</li>
			{/each}
		</ol>
	</section>

	<section class="block" aria-labelledby="experiments">
		<h2 id="experiments">3D experiments</h2>
		<NoteText of={studio.goal} />
		{#if studio.pictures.length > 1}
			<ul class="pictures" role="list">
				{#each studio.pictures.slice(1) as { src, caption } (src)}
					<li><figure><img {src} alt="" width="1600" height="1000" loading="lazy" decoding="async" /><figcaption class="small">{caption}</figcaption></figure></li>
				{/each}
			</ul>
		{/if}
		<div class="panel"><NoteText of={studio.sections.order} /></div>
		{#each [['Result of the first experiment', studio.sections.result], ['Open tests', studio.sections.tests], ['When a result counts', studio.sections.counts]] as const as [title, blocks] (title)}
			{#if blocks.length}<details><summary><h3>{title}</h3></summary><NoteText of={blocks} /></details>{/if}
		{/each}
	</section>

	{#if studio.sections.questions.length}
		<section class="block" aria-labelledby="questions">
			<h2 id="questions">Open decisions</h2>
			<div class="panel"><NoteText of={studio.sections.questions} /></div>
		</section>
	{/if}
	{#if studio.sections.shape.length}
		<details class="block"><summary><h2>Proposed shape, not decided</h2></summary><NoteText of={studio.sections.shape} /></details>
	{/if}
{/if}

<style>
	.step {
		display: grid;
		grid-template-columns: auto minmax(0, 1fr);
		gap: 0.875rem;
		align-items: start;
		scroll-margin-top: 1rem;
	}
	.step > div {
		display: grid;
		gap: 0.25rem;
	}
	.mark {
		display: grid;
		place-items: center;
		width: 1.75rem;
		height: 1.75rem;
		border: 1.5px solid var(--control-line);
		border-radius: 50%;
		font-size: 0.875rem;
		font-weight: 600;
	}
	.now .mark {
		border-color: var(--accent);
		background: var(--accent);
		color: var(--on-accent);
	}
	.done {
		color: var(--muted);
	}
	.pictures {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(9.5rem, 100%), 1fr));
		gap: 1rem;
	}
	figure {
		display: grid;
		gap: 0.375rem;
		margin: 0;
	}
	img {
		display: block;
		width: 100%;
		height: auto;
		aspect-ratio: 8 / 5;
		border-radius: var(--radius-small);
		object-fit: cover;
	}
	summary {
		padding-block: 0.5rem;
	}
	summary :is(h2, h3) {
		display: inline;
	}
	details[open] > summary {
		margin-bottom: 0.5rem;
	}
</style>
