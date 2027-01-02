<script lang="ts">
	// The answer beside the map: one thing with its relations, a what-if or a story.
	import type { AtlasIndex, RelationGroup } from '#lib/atlas/model.js';
	import { inState, STATES, type Fact, type Live, type State } from '#lib/atlas/live.js';
	import { formatAge, formatClock } from '#lib/overview-time.js';
	import { KINDS, type Entity, type Flow } from '#lib/atlas/types.js';
	import { byOwner, connections, countsText, href, offSentence, up, type Place, type View } from '#lib/atlas/view.js';
	import Few from './Few.svelte';
	import Fold from './Fold.svelte';
	import Shape from './Shape.svelte';

	let { index, place, shown, live, states, lost }: {
		index: AtlasIndex;
		place: Place;
		shown: View;
		/** How things are now. Null when the map shows only the plan. */
		live: Live | null;
		states: ReadonlyMap<string, State>;
		/** The server does not answer, so `live` is an old answer. */
		lost: boolean;
	} = $props();

	const attention = $derived(inState(index, live, ['failed', 'old']));
	const working = $derived(inState(index, live, ['running']));
	const measured = $derived(Object.values(live?.facts ?? {}).length);
	const silent = $derived(inState(index, live, ['unknown']).length);

	const at = $derived(shown.at);
	const off = $derived(shown.off);
	const stories = $derived(index.atlas.flows);

	/** In a what-if only the relations that explain it: to what is off or stops. */
	const relations = $derived.by((): RelationGroup[] => {
		if (!at) return [];
		if (!off) return connections(index, at.id);
		const gone = (e: Entity) => ['off', 'stops'].includes(shown.marks.get(e.id) ?? '');
		return index
			.relations(at.id)
			.map((g) => ({ ...g, items: g.items.filter((i) => gone(i.entity)) }))
			.filter((g) => g.items.length);
	});

	const canStop = $derived(at && (at.layer === 'run' || at.layer === 'machine'));
	const exploreHref = $derived.by(() => {
		if (!at) return '';
		if (at.kind === 'project') {
			const repo = at.repos?.[0];
			return `/explore?scope=all&impact=1&at=${encodeURIComponent('project:' + (repo ?? at.name))}`;
		}
		return '';
	});
	const back = $derived(up(place, index));

	/** A short list is open. A long one shows its numbers first. */
	const few = $derived(relations.reduce((sum, g) => sum + g.items.length, 0) <= 8);
	const through = $derived.by(() => {
		if (!at) return [];
		const inside = index.inside(at.id);
		return stories.filter((f) => f.steps.some((s) => inside.has(s.at)));
	});
</script>

{#snippet relation({ entity, label, verb }: RelationGroup['items'][number])}
	{#if verb}<span class="muted">{verb}</span>{' '}{/if}<a href={href({ at: entity.id })}>{entity.name}</a>{#if label}{' '}<span class="muted">{label}</span>{/if}
{/snippet}

{#snippet fact({ state, text, at: time }: Fact)}
	<p class={['fact', 'state-' + state]}>
		<Shape form={state} />
		<span><strong>{STATES[state]}</strong> {text}{#if time}{' '}<span class="muted">{formatAge(time, live!.at)}</span>{/if}</span>
	</p>
{/snippet}

{#snippet one({ entity, fact: { state, text } }: { entity: Entity; fact: Fact })}
	<a class={['story', 'state-' + state]} href={href({ at: entity.id })}>
		<strong><Shape form={state} /> {entity.name}<span class="visually-hidden">, {STATES[state]}</span></strong>
		<span class="muted">{text}</span>
	</a>
{/snippet}

{#snippet story(flow: Flow)}
	<a class="story" href={href({ story: flow.id })}>
		<strong>{flow.title}</strong>
		<span class="muted">{flow.question}</span>
	</a>
{/snippet}

{#snippet inside(e: Entity)}
	{const own = $derived(index.inside(e.id))}
	{const bad = $derived([...attention, ...working].filter(({ entity }) => entity.id !== e.id && own.has(entity.id)))}
	{#each bad as item (item.entity.id)}{@render one(item)}{:else}
		{#if !live?.facts[e.id]}<p class="fact state-{states.get(e.id)}"><Shape form={states.get(e.id)!} /> <strong>{STATES[states.get(e.id)!]}</strong></p>{/if}
	{/each}
{/snippet}

{#snippet affected(title: string, form: 'stops' | 'loses', list: Entity[])}
	{#if list.length}
		<h3 class={form}><Shape {form} /> {title}</h3>
		<dl>
			{#each byOwner(index, list) as owner (owner.id)}
				<dt>{owner.title}</dt>
				<dd>
					{#each owner.items as e, i (e.id)}{i ? ', ' : ''}<a href={href({ off: off!.entity.id, at: e.id })}>{e.name}</a>{/each}
				</dd>
			{/each}
		</dl>
	{/if}
{/snippet}

<aside class="answer" aria-label="Details">
	{#if shown.lost}<p class="lost">This link points to something that is not here.</p>{/if}

	{#if shown.mode === 'rest'}
		{#if live}
			<section class="today">
				<h2>Now</h2>
				<p class={['fine', { late: lost }]}>{lost ? `No connection. This is from ${formatClock(live.at)}.` : `${formatClock(live.at)} · ${measured} things measured`}{#if silent}, {silent} silent{/if}</p>
				{#if attention.length}<h3>Needs a look</h3><Few items={attention} first={6} row={one} />{/if}
				{#if working.length}<h3>At work</h3><Few items={working} first={6} row={one} />{/if}
				{#if !attention.length && !working.length}<p>{silent === measured ? 'Nothing answers at the moment.' : 'Nothing needs you, and nothing works right now.'}</p>{/if}
			</section>
		{/if}
		<h2 tabindex="-1">Follow one through</h2>
		<Few items={stories} first={12} row={story} />
	{:else}
		<nav aria-label="Where you are">
			<ol>
				<li><a href={href({})}>Everything</a></li>
				{#if off && at}
					<li><a href={href({ off: off.entity.id })}>{off.entity.name} is off</a></li>
				{:else if !shown.story}
					{#each index.path((at ?? off?.entity)!.id).slice(0, off ? undefined : -1) as e (e.id)}
						<li><a href={href({ at: e.id })}>{e.name}</a></li>
					{/each}
				{/if}
			</ol>
		</nav>

		{#if at}
			<h2 tabindex="-1">{at.name}</h2>
			<p class="kind">
				{KINDS[at.kind].label}{#if at.past}, finished{/if}
			</p>
			{#if off}
				<p class="effect">
					{#if shown.marks.get(at.id) === 'stops'}<Shape form="stops" /> Stops
					{:else if shown.marks.get(at.id) === 'loses'}<Shape form="loses" /> Loses something
					{:else if shown.marks.get(at.id) === 'around'}Contains something that stops or loses something
					{:else if shown.marks.get(at.id) === 'off'}Off
					{:else}Goes on as before{/if}
				</p>
				{#each relations as group (group.title)}
					<h3>{group.title}</h3>
					<Few items={group.items} row={relation} />
				{/each}
				<p class="actions"><a class="button" href={href({ at: at.id })}>Show it on its own</a></p>
			{:else}
				{#each live?.facts[at.id] ?? [] as own, i (i)}{@render fact(own)}{/each}
				{#if states.has(at.id)}{@render inside(at)}{/if}
				<p>{at.summary}</p>
				{#if at.detail}<p>{at.detail}</p>{/if}
				{#if countsText(index, at)}<p class="fine">{countsText(index, at)}</p>{/if}
				{#if canStop || at.source || at.page || exploreHref}
					<p class="actions">
						{#if canStop}<a class="button" href={href({ off: at.id })}>What if it {at.layer === 'machine' ? 'is off' : 'stops'}?</a>{/if}
						{#if exploreHref}<a class="button" data-sveltekit-reload href={exploreHref}>Trace in Explore</a>{/if}
						{#if at.page}<a class="button" href={at.page}>Open the page</a>{/if}
						{#if at.source}<a href={at.source}>{at.source.includes('github.com') ? 'Open the code' : 'Read more'}</a>{/if}
					</p>
				{/if}
				{#each relations as group (group.title)}
					<Fold title={group.title} n={group.items.length} open={few}><Few items={group.items} row={relation} /></Fold>
				{/each}
				{#if at.repos}
					<Fold title="Repositories" n={at.repos.length} open={few}>
						<Few items={at.repos}>{#snippet row(repo: string)}<a href="https://github.com/{repo}">{repo}</a>{/snippet}</Few>
					</Fold>
				{/if}
				{#if through.length}
					<Fold title="Stories" n={through.length}><Few items={through} row={story} /></Fold>
				{/if}
			{/if}
		{:else if off}
			<h2 tabindex="-1">{offSentence(off.entity, off.impact)}</h2>
			<p class="actions"><a class="button" href={href(back ?? {})}>Turn it back on</a></p>
			{@render affected('Stops', 'stops', off.impact.stops)}
			{@render affected('Loses something', 'loses', off.impact.loses)}
			<p class="fine">Worked out from this map. Nothing is really switched off.</p>
		{:else if shown.story}
			{const { flow, step } = $derived(shown.story)}
			{const last = $derived(step === flow.steps.length)}
			<h2 tabindex="-1">{flow.title}</h2>
			<p class="muted">{flow.question}</p>
			<ol class="steps">
				{#each flow.steps as s, i (i)}
					<li aria-current={i + 1 === step ? 'step' : undefined}>
						<a href={href({ story: flow.id, step: i + 1 })}>{index.get(s.at)!.name}</a>
						<p>{s.text}</p>
					</li>
				{/each}
			</ol>
			<p class="actions">
				{#if step > 1}<a class="button" href={href({ story: flow.id, step: step - 1 })}>Back</a>{/if}
				<a class="button primary" href={last ? href({}) : href({ story: flow.id, step: step + 1 })}>{last ? 'Done' : 'Next'}</a>
				<a href={href({ at: flow.steps[step - 1]!.at })}>About {index.get(flow.steps[step - 1]!.at)!.name}</a>
			</p>
		{/if}
	{/if}
</aside>

<style>
	.answer {
		min-width: 0;
		font-size: 0.9375rem;
		line-height: 1.45;
	}

	h2 {
		margin: 0;
		font-size: 1.25rem;
		line-height: 1.2;
		outline: none;
	}

	/* Focus arrives here after each selection. The ring shows only for the keyboard. */
	h2:focus-visible {
		outline: 2px solid var(--accent);
		outline-offset: 4px;
		border-radius: 2px;
	}

	h2 + :global(details) {
		margin-top: 0.75rem;
	}

	h3 {
		display: flex;
		align-items: center;
		gap: 0.4rem;
		margin: 1rem 0 0.25rem;
		font-size: 0.8125rem;
		letter-spacing: 0;
		line-height: 1.3;
		color: var(--muted);
	}

	h3.stops :global(svg),
	.effect :global([data-form='stops']) {
		color: var(--alarm);
	}

	h3.loses :global(svg),
	.effect :global([data-form='loses']) {
		color: var(--attention);
	}

	p {
		margin: 0.6rem 0 0;
	}

	ol {
		list-style: none;
		margin: 0;
		padding: 0;
	}

	nav ol {
		display: flex;
		flex-wrap: wrap;
		margin-bottom: 0.6rem;
		font-size: 0.8125rem;
		color: var(--muted);
	}

	nav a {
		display: inline-block;
		padding-block: 0.25rem;
		text-decoration: none;
	}

	nav a:hover {
		color: var(--accent);
		text-decoration: underline;
	}

	/* After the name, so that a new line never starts with the sign. */
	nav li:not(:last-child)::after {
		content: '›' / '';
		padding-inline: 0.4rem;
	}

	.kind {
		margin-top: 0.2rem;
		font-size: 0.8125rem;
		color: var(--muted);
	}

	.effect {
		display: flex;
		align-items: center;
		gap: 0.4rem;
		font-weight: 500;
	}

	.fine + .fine {
		margin-top: 0;
	}

	.fine {
		font-size: 0.8125rem;
		color: var(--muted);
	}

	.lost {
		margin: 0 0 1rem;
		padding: 0.6rem 0.8rem;
		border: 1px solid var(--line);
		border-radius: 0.75rem;
	}

	.answer :global(li .muted) {
		font-size: 0.8125rem;
	}

	dl {
		margin: 0;
		font-size: 0.875rem;
		line-height: 1.5;
	}

	dt {
		margin-top: 0.4rem;
		font-size: 0.75rem;
		color: var(--muted);
	}

	dd {
		margin: 0;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.6rem 0.9rem;
		margin-block: 1rem;
		font-size: 0.875rem;
	}

	.story {
		display: grid;
		gap: 0.1rem;
		padding-block: 0.4rem;
		text-decoration: none;
	}

	.story strong {
		font-weight: 500;
		font-size: 0.9375rem;
	}

	.story:hover strong {
		color: var(--accent);
	}

	.today {
		margin-bottom: 1.75rem;
	}

	.late {
		color: var(--warn);
	}

	.fact {
		display: flex;
		align-items: baseline;
		gap: 0.45rem;
	}

	.fact strong {
		font-weight: 600;
	}

	.fact :global(svg),
	.story :global(svg) {
		color: var(--state);
	}

	.steps {
		margin-top: 1rem;
	}

	.steps li {
		counter-increment: step;
		padding: 0.5rem 0 0.5rem 0.8rem;
		border-inline-start: 2px solid var(--line);
	}

	.steps li[aria-current] {
		border-color: var(--accent);
	}

	.steps a {
		font-weight: 600;
		font-size: 0.875rem;
		text-decoration: none;
	}

	.steps a::before {
		content: counter(step) '. ';
		color: var(--muted);
		font-weight: 400;
	}

	.steps p {
		margin: 0.1rem 0 0;
		font-size: 0.875rem;
	}

	.steps li:not([aria-current]) p {
		color: var(--muted);
	}
</style>
