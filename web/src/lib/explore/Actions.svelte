<script lang="ts">
	import { onDestroy, tick, type Snippet } from 'svelte';
	import { send } from '#lib/records/send.js';
	import { ZONE } from '#lib/overview-time.js';
	import { localTime } from '#lib/trips/time.js';
	import type { Act } from './edits.svelte.js';
	import { describe, offersFor, QUIET, tripsFor, type Answer, type Offer, type Offered, type Preview } from './offers.js';
	import type { ExploreLink, ExploreNode } from './types.js';

	/** What the owner can do with a record. A tap shows the change in one line, and only Save writes it. */
	let { record, nodes, links, offered, busy, open = $bindable(false), onact, lead, more = [] }: {
		record: ExploreNode;
		nodes: ExploreNode[];
		links: ExploreLink[];
		offered: Offered;
		busy: boolean;
		/** A choice or a preview is on the screen. */
		open?: boolean;
		onact: (act: Act, title: string, text: string) => Promise<{ problem: string; stale: boolean } | undefined>;
		/** The first button of the row. */
		lead?: Snippet;
		/** Buttons of the details that no action of a record stands for, such as a link. */
		more?: { id: string; label: string; expanded: boolean; run: () => void }[];
	} = $props();

	const uid = $props.id();
	const kind = $derived(offered[record.kind]);
	const raw = $derived(record.id.slice(record.id.indexOf(':') + 1));
	const offers = $derived(offersFor(record, offered));
	const buttons = $derived(offers.map((offer) => ({ ...offer, expanded: chosen?.id === offer.id, run: () => toggle(offer) })));
	const others = $derived(more.map((one) => ({ ...one, run: () => (close(), one.run()) })));
	/** One answer of a few, such as the verdict, has a line of its own. Taking it back waits in the menu. */
	const answers = $derived(buttons.filter((one) => one.current !== undefined));
	const plain = $derived(buttons.filter((one) => one.current === undefined));
	const room = $derived(answers.length ? 0 : QUIET);
	// A record without actions has room for a link. Otherwise the link waits in the menu.
	const quiet = $derived(buttons.length ? plain.slice(0, room) : others);
	const rest = $derived(buttons.length ? [...plain.slice(room), ...others] : []);

	let chosen = $state.raw<Offer>();
	let value = $state('');
	let preview = $state.raw<Preview>();
	let problem = $state('');
	let saving = $state(false);
	let row = $state<HTMLElement>();
	let menu = $state<HTMLElement>();
	/** An answer for an older choice must not show. */
	let turn = 0;
	let timer: ReturnType<typeof setTimeout>;
	onDestroy(() => (turn++, clearTimeout(timer)));

	const nameOf = (id: string) => nodes.find((node) => node.id === `trip:${id}`)?.label;
	const choices = $derived(chosen?.asks?.type === 'id' ? tripsFor(record.id, nodes, links, localTime(Date.now(), ZONE).date) : []);
	const values = $derived(chosen ? { ...chosen.values, ...(chosen.asks ? { [chosen.asks.name]: value } : {}) } : {});

	function close() {
		turn++;
		clearTimeout(timer);
		[chosen, preview, problem, open] = [undefined, undefined, '', false];
	}
	/** The button that opened the preview can be gone after a change. */
	async function leave() {
		const from = chosen?.id;
		close();
		await tick();
		const all = [...(row?.querySelectorAll<HTMLElement>('button') ?? [])];
		(all.find((button) => button.dataset.offer === from) ?? all.at(0))?.focus();
	}
	function toggle(offer: Offer) {
		if (chosen?.id === offer.id) return close();
		close();
		for (const one of more) if (one.expanded) one.run();
		// The choice that stands already is taken back, where that is possible.
		const target = (offer.current && offers.find(({ action, values }) => action === offer.action && Object.values(values)[0] === '')) || offer;
		if (offer.current && target === offer) return;
		[chosen, open] = [target, true];
		value = target.asks ? (record.state?.[target.asks.name] ?? '') : '';
		if (!target.asks) void look();
	}
	/** Asks the server what the change does. It saves nothing. */
	async function look(before = '') {
		if (!chosen || !kind) return;
		const mine = ++turn;
		problem = before;
		const { action } = chosen;
		const show = (next: Preview | undefined, message = '') => {
			if (mine === turn) [preview, problem] = [next, message || problem];
		};
		let revision = '';
		try {
			const response = await fetch(`/api/records/${kind.records}/${encodeURIComponent(raw)}`, { cache: 'no-store' });
			if (!response.ok) return show(undefined, response.status === 404 ? `This ${record.kind} does not exist any more.` : `Cannot read this ${record.kind}. Try again.`);
			({ revision } = (await response.json()) as { revision: string });
		} catch {
			return show(undefined, 'No connection. Nothing was changed.');
		}
		if (mine !== turn) return;
		const answer = await send<Answer>('POST', `${kind.address}/${action}`, { kind: kind.records, id: raw, revision, values });
		if ('problem' in answer) return show(undefined, answer.problem);
		show({ revision, line: describe(answer.done.changes, kind.unset, nameOf) });
	}
	/** A date changes with each key, so the preview waits for a pause. */
	function ask() {
		turn++;
		preview = undefined;
		problem = '';
		clearTimeout(timer);
		if (value || chosen?.asks?.clears) timer = setTimeout(look, 250);
	}
	/** The button keeps the focus while it waits, so it is never `disabled`. */
	async function save() {
		if (!chosen || !kind || !preview?.line || saving || busy) return;
		saving = true;
		const { revision, line } = preview;
		const mine = turn;
		const failed = await onact({ address: kind.address, action: chosen.action, body: { kind: kind.records, id: raw, revision, values } }, record.label, line);
		saving = false;
		if (mine !== turn) return;
		if (!failed) return leave();
		// Somebody changed the record meanwhile. The new preview starts from what it has now.
		if (failed.stale) await look('This changed in the meantime, so nothing was saved. Now the change is:');
		else problem = failed.problem;
	}
	function menuKey(event: KeyboardEvent) {
		const items = [...(menu?.querySelectorAll<HTMLElement>('button') ?? [])];
		const at = items.indexOf(document.activeElement as HTMLElement);
		const to = { ArrowDown: at + 1, ArrowUp: at - 1, Home: 0, End: items.length - 1 }[event.key];
		if (to !== undefined) {
			items.at(to % items.length)?.focus();
			event.preventDefault();
		}
		// Escape closes the menu and not the details behind it.
		event.stopPropagation();
	}
</script>

<!-- svelte-ignore a11y_no_static_element_interactions (Escape leaves the preview before it closes the details) -->
<div
	onkeydown={(event) => {
		if (event.key !== 'Escape' || !chosen) return;
		event.stopPropagation();
		void leave();
	}}
>
	{#if lead || buttons.length}
		<div class="actions" bind:this={row}>
			{@render lead?.()}
			{#each quiet as one (one.id)}
				<button class="button" data-offer={one.id} aria-expanded={one.expanded} disabled={saving} onclick={one.run}>{one.label}</button>
			{/each}
			{#if rest.length}
				<button class="button icon more" popovertarget="{uid}-more" aria-haspopup="menu" aria-label="More actions" disabled={saving}>
					<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 12h.01M12 12h.01M18 12h.01" /></svg>
				</button>
				<div id="{uid}-more" class="menu" role="menu" tabindex="-1" aria-label="More actions" popover="auto" bind:this={menu} onkeydown={menuKey} ontoggle={(event) => event.newState === 'open' && menu?.querySelector('button')?.focus()}>
					{#each rest as one (one.id)}<button role="menuitem" tabindex="-1" onclick={() => (menu?.hidePopover(), one.run())}>{one.label}</button>{/each}
				</div>
			{/if}
			{#if answers.length}
				<div class="choices" role="group" aria-label={answers[0]!.group}>
					{#each answers as one (one.id)}<button data-offer={one.id} aria-pressed={one.current} aria-expanded={one.expanded} disabled={saving} onclick={one.run}>{one.label}</button>{/each}
				</div>
			{/if}
		</div>
	{/if}
	<div class={['preview', { empty: !chosen || !(chosen.asks || preview || problem) }]}>
		{#if chosen?.asks}
			{const asks = $derived(chosen.asks)}
			<div class="field">
				<label for="{uid}-value">{asks.label}</label>
				{#if asks.type === 'id'}
					<select id="{uid}-value" class="input" bind:value disabled={saving} onchange={ask}>
						<option value="">{choices.length ? `Choose a ${asks.label.toLowerCase()}` : `No other ${asks.label.toLowerCase()}`}</option>
						{#each choices as node (node.id)}<option value={node.id.slice(node.id.indexOf(':') + 1)}>{node.label}{node.start ? ` · ${node.start}` : ''}</option>{/each}
					</select>
				{:else}
					<div class="day">
						<input id="{uid}-value" class="input" type="date" bind:value disabled={saving} oninput={ask} />
						{#if asks.clears && value && record.state?.[asks.name]}<button class="button quiet" disabled={saving} onclick={() => ((value = ''), ask())}>No date</button>{/if}
					</div>
				{/if}
			</div>
		{/if}
		<div role="status">
			{#if problem}<p class="problem">{problem}</p>{/if}
			{#if preview}<p class="line">{preview.line || 'This changes nothing.'}</p>{/if}
		</div>
		{#if chosen}
			<div class="decide">
				{#if preview?.line}<button class="button primary" aria-disabled={saving || busy} onclick={save}>Save</button>{/if}
				<button class="button quiet" disabled={saving} onclick={leave}>{preview?.line || chosen.asks ? 'Cancel' : 'Close'}</button>
			</div>
		{/if}
	</div>
</div>

<style>
	.actions {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
		margin: 0.8rem 0;
	}
	.choices {
		display: flex;
		flex: 1 0 100%;
		margin-top: 0.125rem;
		padding: 0.1875rem;
		border-radius: calc(var(--target) / 2);
		background: var(--control);
	}
	.choices button {
		flex: 1;
		min-height: calc(var(--target) - 0.375rem);
		padding: 0 0.5rem;
		border: 0;
		border-radius: calc(var(--target) / 2 - 0.1875rem);
		background: none;
		color: var(--muted);
		font-size: 0.9375rem;
		font-weight: 560;
		cursor: pointer;
	}
	.choices button:hover {
		color: var(--text);
	}
	.choices [aria-pressed='true'] {
		background: var(--chosen);
		color: var(--text);
		box-shadow: inset 0 1px 0 light-dark(#ffffff, rgb(255 255 255 / 0.14)), 0 1px 3px rgb(9 40 43 / 0.16);
	}
	/* What the preview is about. */
	.choices [aria-expanded='true'] {
		color: var(--accent);
		box-shadow: inset 0 0 0 1.5px var(--accent);
	}
	.actions .button[aria-expanded='true'] {
		color: var(--accent);
	}
	.more svg {
		stroke-width: 3;
	}
	/* The top layer, so that the sheet does not cut it. */
	.menu {
		position-area: block-end span-inline-end;
		position-try-fallbacks: flip-block, flip-inline;
		inset: auto;
		margin: 0.375rem 0;
		min-width: 11rem;
		padding: 0.375rem;
		border: 0;
		border-radius: 1.25rem;
		background: var(--surface);
		color: var(--text);
		box-shadow: var(--shadow);
		outline: none;
	}
	@supports not (position-area: block-end) {
		.menu {
			inset: 0;
			margin: auto;
		}
	}
	.menu button {
		display: block;
		width: 100%;
		min-height: var(--target);
		padding: 0 0.75rem;
		border: 0;
		border-radius: 0.875rem;
		background: none;
		color: inherit;
		text-align: left;
		cursor: pointer;
	}
	.menu button:hover {
		background: var(--fill);
	}
	.preview {
		display: grid;
		gap: 0.75rem;
		margin: 0.8rem 0;
		padding: 0.875rem;
		border-radius: 1.25rem;
		background: var(--fill);
	}
	/* It stays in the page, so that a screen reader hears the first preview too. */
	.preview.empty {
		position: absolute;
		width: 1px;
		height: 1px;
		padding: 0;
		overflow: hidden;
		clip-path: inset(50%);
	}
	.preview:not(.empty) [role='status']:empty {
		display: none;
	}
	.line {
		font-weight: 560;
		overflow-wrap: anywhere;
	}
	.problem {
		color: var(--danger);
	}
	.problem + .line {
		margin-top: 0.5rem;
	}
	.day,
	.decide {
		display: flex;
		align-items: center;
		gap: 0.375rem;
	}
	.day .input {
		flex: 1;
	}
</style>
