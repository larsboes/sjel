<script lang="ts" module>
	export type SortCard = {
		id: string;
		revision: string;
		title: string;
		href: string;
		facts: string[];
		/** What helps to decide, as plain text. */
		text: string;
		similar?: { title: string; href: string }[];
		day: string | null;
		doing: boolean;
	};
	export type SortMove = {
		label: string;
		/** Without `values` the record stays where it is, and this device does not ask again for a while. */
		values?: (card: SortCard, today: string) => Record<string, string>;
		/** The place where it stays also counts as an answer. */
		seen?: true;
	};
</script>

<script lang="ts">
	import { untrack } from 'svelte';
	import { ZONE } from '#lib/overview-time.js';
	import { localTime } from '#lib/trips/time.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import { send } from './send.js';
	import { leftToSort, readSeen, writeSeen } from './sorted.js';

	/**
	 * One record after the other, with one tap or one key for each answer. An answer is saved in the background, so the
	 * next card never waits. Undo brings the last card back.
	 */
	type Props = { title: string; kind: 'tasks' | 'projects'; cards: SortCard[]; /** Three in a line. Their keys are 1 to 9 in this order. */ answers: SortMove[]; onclose: (changed: boolean) => void };
	let { title, kind, cards, answers, onclose }: Props = $props();
	const today = localTime(Date.now(), ZONE).date;
	let seen = untrack(() => readSeen(kind));
	/** Fixed while the sheet is open, so a card never jumps. */
	let queue = $state.raw(untrack(() => leftToSort(cards, seen)));
	let at = $state(0);
	type Step = { at: number; card: SortCard; saved: Promise<string> | null };
	let steps = $state.raw<Step[]>([]);
	let problem = $state('');
	let undoing = $state(false);
	let changed = false;
	const card = $derived(queue[at]);

	function forget(id: string) {
		const { [id]: _, ...others } = seen;
		seen = others;
		writeSeen(kind, seen);
	}
	/** The batch of the change, or an empty text when nothing was saved. */
	async function save(of: SortCard, values: Record<string, string>): Promise<string> {
		const answer = await send<{ batch: string }>('PATCH', `/api/records/${kind}/${encodeURIComponent(of.id)}`, { revision: of.revision, values });
		if (!('problem' in answer)) {
			changed = true;
			return answer.done.batch;
		}
		problem = `“${of.title}”: ${answer.problem}`;
		steps = steps.filter((step) => step.card !== of);
		forget(of.id);
		// It comes again at the end. One that changed elsewhere needs its new version first.
		if (!answer.stale) queue = [...queue, { ...of }];
		return '';
	}
	function go(values: Record<string, string> | null, keep: boolean) {
		if (!card || undoing) return;
		problem = '';
		if (keep) {
			seen = { ...seen, [card.id]: Date.now() };
			writeSeen(kind, seen);
		}
		steps = [...steps, { at, card, saved: values ? save(card, values) : null }];
		at += 1;
	}
	const answer = ({ values, seen: stays }: SortMove) => card && go(values ? values(card, today) : null, !values || !!stays);

	async function undo() {
		const last = steps.at(-1);
		if (!last || undoing) return;
		undoing = true;
		const batch = await last.saved;
		// The save failed meanwhile, so there is nothing to take back and the reason stays.
		if (!steps.includes(last)) {
			undoing = false;
			return;
		}
		const back = batch ? await send<{ kept: number }>('POST', '/api/records/undo', { batch }) : null;
		undoing = false;
		if (back && 'problem' in back) {
			problem = back.problem;
			return;
		}
		if (back?.done.kept) {
			// The card shows the old version, so it does not come back.
			[steps, problem] = [steps.slice(0, -1), `“${last.card.title}” changed again since and keeps the newer values.`];
			return;
		}
		forget(last.card.id);
		[steps, at, problem] = [steps.slice(0, -1), last.at, ''];
	}

	function key(event: KeyboardEvent) {
		if ((event.target as Element).matches('input, textarea, select') || event.altKey) return;
		const command = event.metaKey || event.ctrlKey;
		if (command ? event.key === 'z' && !event.shiftKey : event.key === 'Backspace' || event.key === 'u') {
			event.preventDefault();
			return void undo();
		}
		if (command || event.repeat) return;
		const move = answers[Number(event.key) - 1];
		if (move) answer(move);
	}
	async function close() {
		await Promise.allSettled(steps.map(({ saved }) => saved));
		onclose(changed);
	}
</script>

<svelte:window onkeydown={key} />

<Sheet {title} onclose={close}>
	<div class="all">
		{#if card}
			<div class="card" aria-live="polite">
				{#key at}
					<div class="face">
						<p class="muted small number">{queue.length - at} left</p>
						<h3><a href={card.href}>{card.title}</a></h3>
						{#if card.facts.length}<p class="facts">{#each card.facts as fact (fact)}<span>{fact}</span>{/each}</p>{/if}
						{#if card.text}<p class="text">{card.text}</p>{/if}
						{#if card.similar?.length}<p class="small">Similar: {#each card.similar as one, i (one.href)}{i ? ', ' : ''}<a href={one.href}>{one.title}</a>{/each}</p>{/if}
					</div>
				{/key}
			</div>
			<div class="answers">
				{#each answers as move, n (move.label)}<button type="button" class="button" disabled={undoing} onclick={() => answer(move)}>{move.label}<kbd aria-hidden="true">{n + 1}</kbd></button>{/each}
			</div>
		{:else}
			<p class="end" role="status">Everything here has its place.</p>
		{/if}
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
		<p class="foot">
			<button type="button" class="button quiet" disabled={!steps.length || undoing} onclick={undo}>Undo{#if steps.length}<span class="what">{steps.at(-1)!.card.title}</span>{/if}</button>
		</p>
	</div>
</Sheet>

<style>
	.all {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	/* One height for most cards, so the answers stay under the finger. */
	.card {
		display: grid;
		min-height: 13rem;
		padding: 1rem 1.125rem;
		border-radius: 1.25rem;
		background: var(--card);
		box-shadow: var(--raise);
	}
	.face {
		display: grid;
		align-content: start;
		gap: 0.5rem;
		min-width: 0;
		animation: arrive 200ms cubic-bezier(0.2, 0, 0, 1);
	}
	@keyframes arrive {
		from {
			opacity: 0;
			translate: 1.25rem 0;
		}
	}
	h3 {
		font-size: 1.5rem;
		font-weight: 660;
		letter-spacing: -0.02em;
		line-height: 1.2;
		overflow-wrap: anywhere;
	}
	h3 a:not(:hover) {
		color: inherit;
		text-decoration: none;
	}
	.text {
		display: -webkit-box;
		overflow: hidden;
		-webkit-box-orient: vertical;
		-webkit-line-clamp: 4;
		line-clamp: 4;
		overflow-wrap: anywhere;
		white-space: pre-line;
	}
	.answers {
		display: grid;
		grid-template-columns: repeat(3, minmax(0, 1fr));
		gap: 0.5rem;
	}
	.answers .button {
		min-height: 3rem;
		padding-inline: 0.5rem;
	}
	kbd {
		color: var(--muted);
		font: inherit;
		font-size: 0.8125rem;
		font-weight: 500;
	}
	/* Only who has a keyboard needs the keys. */
	@media not ((hover: hover) and (pointer: fine)) {
		kbd {
			display: none;
		}
	}
	.end {
		padding: 3rem 0;
		font-size: 1.25rem;
		font-weight: 620;
		text-align: center;
	}
	.foot {
		display: flex;
		min-width: 0;
	}
	.foot .button {
		min-width: 0;
		max-width: 100%;
		margin-left: -0.9375rem;
	}
	.what {
		overflow: hidden;
		color: var(--muted);
		font-weight: 500;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
</style>
