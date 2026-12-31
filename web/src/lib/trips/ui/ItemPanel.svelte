<script lang="ts">
	import { alternativesOf, findItem, mainItems } from '../apply.js';
	import { spanOf } from '../insights.js';
	import { fieldsPlace, itemKindName, ownKind, type OwnKind } from '../custom.js';
	import { KIND_LABELS, KINDS, nameOf, NEEDS_SOURCE, STATE_LABELS, STATES, type Item, type ItemChanges, type Kind, type Operation, type State } from '../model.js';
	import { decimals, editMoney, parseMoney } from '../money.js';
	import { formatDuration, shortDay } from '../time.js';
	import { parseDuration } from '../options.js';
	import { sourceLink } from '../ticket.js';
	import Field from './Field.svelte';
	import Icon from './Icon.svelte';
	import OwnFields from './OwnFields.svelte';
	import OwnKindForm from './OwnKindForm.svelte';
	import OwnValues from './OwnValues.svelte';
	import type { Planner } from './planner.svelte.js';

	type Props = {
		planner: Planner;
		/** The owner component makes a new panel for another item, so a save never reaches the wrong one. */
		id: string;
		onclose: () => void;
		oncompare: (id: string) => void;
		onopen: (id: string, edits?: boolean) => void;
	};
	let { planner, id: itemId, onclose, oncompare, onopen }: Props = $props();
	const uid = $props.id();

	const view = $derived(planner.view);
	const found = $derived(findItem(view.plan, itemId));
	const locked = $derived(planner.readonly);

	/** Fields that stay away until the item has them or the owner asks for them. */
	const EXTRAS = { booking: 'Booking code', links: 'Link', directions: 'Directions', notes: 'Note', zones: 'Time zone' };
	type Extra = keyof typeof EXTRAS;
	let opened = $state<Extra[]>([]);
	let pendingState = $state<State>();
	let addsSource = $state(false);
	let stateError = $state('');

	const TIMES: Record<Kind, [string, string, string]> = {
		stay: ['Check-in', 'Check-out', 'Nights'],
		transport: ['Departs', 'Arrives', 'Days later'],
		activity: ['Starts', 'Ends', ''],
		note: ['Time', '', '']
	};

	async function save(changes: ItemChanges, summary = 'Saved') {
		return planner.change(summary, [{ type: 'update_item', item_id: itemId, changes }], { quiet: true });
	}
	const text = (field: 'title' | 'location' | 'destination' | 'booking' | 'directions' | 'notes') => (value: string) =>
		save({ [field]: value });
	const orNull = (field: 'time' | 'end_time' | 'timezone' | 'end_timezone') => (value: string) =>
		save({ [field]: value.trim() || null });
	async function saveCost(value: string) {
		try {
			return await save({ cost_minor: parseMoney(value, found!.item.currency) });
		} catch (problem) {
			return (problem as Error).message;
		}
	}
	async function saveCurrency(value: string) {
		const currency = value.trim().toUpperCase();
		const { cost_minor, currency: old } = found!.item;
		if (!/^[A-Z]{3}$/.test(currency)) return 'A currency has three letters, such as EUR.';
		// The amount that the owner sees stays, also when the new currency has other decimals.
		const scale = 10 ** (decimals(currency) - decimals(old));
		const amount = cost_minor === null ? null : cost_minor * scale;
		if (amount !== null && !Number.isInteger(amount)) return `${currency} has fewer decimals. Change the amount first.`;
		return save({ currency, cost_minor: amount });
	}
	async function saveMinutes(value: string) {
		try {
			return await save({ minutes: parseDuration(value) });
		} catch (problem) {
			return (problem as Error).message;
		}
	}
	async function saveDays(value: string) {
		const days = Number(value || 0);
		return Number.isInteger(days) ? save({ end_days: days }) : 'Write a whole number.';
	}

	async function chooseState(state: State) {
		stateError = '';
		if (NEEDS_SOURCE.includes(state) && !found!.item.source_ids.length) {
			pendingState = state;
			return;
		}
		pendingState = undefined;
		stateError = (await save({ state })) ?? '';
	}
	async function addSource(event: SubmitEvent) {
		event.preventDefault();
		const data = new FormData(event.currentTarget as HTMLFormElement);
		const known = String(data.get('known') ?? '');
		const title = String(data.get('title')).trim();
		let url = String(data.get('url')).trim();
		if (url && !/^https?:\/\//.test(url)) url = `https://${url}`;
		if (!known && !title) {
			stateError = 'Name the source, such as the booking email.';
			return;
		}
		const id = known || crypto.randomUUID();
		const operations: Operation[] = known ? [] : [{ type: 'add_source', source: { id, title, url, notes: '' } }];
		const { state, source_ids } = found!.item;
		operations.push({ type: 'update_item', item_id: itemId, changes: { state: pendingState ?? state, source_ids: [...source_ids, id] } });
		stateError = (await planner.change('Source added', operations, { quiet: true })) ?? '';
		if (!stateError) {
			pendingState = undefined;
			addsSource = false;
		}
	}
	async function addLink(event: SubmitEvent) {
		event.preventDefault();
		const form = event.currentTarget as HTMLFormElement;
		let url = String(new FormData(form).get('url')).trim();
		if (!url) return;
		if (!/^https?:\/\//.test(url)) url = `https://${url}`;
		const host = URL.parse(url)?.hostname.replace(/^www\./, '');
		if (!host) return;
		if (!(await planner.change('Link added', [{ type: 'update_item', item_id: itemId, changes: { links: [...found!.item.links, { title: host, url }] } }]))) form.reset();
	}

	let kindForm = $state<'new' | 'change'>();
	/** A stay covers a night, so its days change with the kind. */
	const kindChanges = (kind: Kind, own?: OwnKind): ItemChanges => {
		const { kind: old, end_days } = found!.item;
		return { kind, ...(own && { custom_kind: own.id }), end_days: kind === 'stay' ? Math.max(1, end_days) : old === 'stay' ? 0 : end_days };
	};
	const setKind = (kind: Kind, own?: OwnKind) => planner.change('Saved', [{ type: 'update_item', item_id: itemId, changes: kindChanges(kind, own) }]);

	const siblings = $derived(found ? mainItems(found.day) : []);
	const at = $derived(siblings.findIndex((i) => i.id === itemId));
	function step(by: number) {
		const before = by < 0 ? siblings[at - 1]!.id : (siblings[at + 2]?.id ?? null);
		void planner.change('Moved', [{ type: 'move_item', item_id: itemId, day_id: found!.day.id, before }]);
	}
	function moveTo(day: string) {
		const target = view.plan.days.find((d) => d.id === day)!;
		const where = target.date ? shortDay(target.date) : target.title || 'another day';
		void planner.change(`Moved to ${where}`, [{ type: 'move_item', item_id: itemId, day_id: day }]);
	}
	async function remove() {
		if (!(await planner.change('Removed', [{ type: 'remove_item', item_id: itemId }]))) onclose();
	}
	async function addAlternative() {
		const { item, day } = found!;
		const id = crypto.randomUUID();
		const other: Item = { ...structuredClone(item), id, title: 'Alternative', place_id: null, booking: '', links: [], notes: '', directions: '', cost_minor: null, state: 'unverified' as const, source_ids: [], alternative_to: itemId };
		// They describe the other one, like its notes.
		delete other.fields;
		delete other.google_place_id;
		if (!(await planner.change('Alternative added', [{ type: 'add_item', day_id: day.id, item: other }]))) onopen(id, true);
	}
</script>

{#if found}
	{const { item, day } = $derived(found)}
	{const [startLabel, endLabel, daysLabel] = $derived(TIMES[item.kind])}
	{const place = $derived(item.place_id === null ? undefined : view.places[item.place_id])}
	{const span = $derived(spanOf(view.plan, day, item))}
	{const alternatives = $derived(alternativesOf(day, item.id))}
	{const has = $derived({
		booking: !!item.booking,
		links: item.links.length > 0,
		directions: !!item.directions,
		notes: !!item.notes,
		zones: item.timezone !== null || item.end_timezone !== null
	})}
	{const shows = (extra: Extra) => has[extra] || (!locked && opened.includes(extra))}
	<div class="panel">
		<div class="title">
			<Field label="Name" hideLabel plain readonly={locked} value={item.title} onsave={text('title')} input={{ placeholder: place?.name ?? 'Name' }} />
			{#if place && item.title}<p class="muted small">{place.name}</p>{/if}
		</div>

		{#if !locked || item.time || item.end_time || item.end_days}
			<div class="group">
				<div class="times">
					<Field label={startLabel} readonly={locked} value={item.time ?? ''} onsave={orNull('time')} input={{ type: 'time' }} />
					{#if endLabel}
						<Field label={endLabel} readonly={locked} value={item.end_time ?? ''} onsave={orNull('end_time')} input={{ type: 'time' }} />
					{/if}
					{#if daysLabel}
						<Field label={daysLabel} readonly={locked} value={String(item.end_days)} onsave={saveDays} input={{ type: 'number', min: item.kind === 'stay' ? 0 : -1, max: 366, inputmode: 'numeric' }} />
					{/if}
				</div>
				{#if span?.end && item.kind !== 'stay'}
					<p class="muted small">
						{formatDuration(span.end - span.start)}, calculated{item.end_timezone && item.end_timezone !== (item.timezone ?? view.plan.timezone) ? ' across time zones' : ''}
					</p>
				{/if}
				{#if !span?.end && (item.kind === 'transport' || item.kind === 'activity')}
					<Field label="Duration" readonly={locked} value={item.minutes === null ? '' : formatDuration(item.minutes * 60_000)} onsave={saveMinutes} input={{ placeholder: 'Such as 4 h 20 min' }} />
				{/if}
				{#if shows('zones')}
					<div class="two">
						<Field label="Time zone" readonly={locked} value={item.timezone ?? ''} onsave={orNull('timezone')} input={{ list: 'time-zones', placeholder: view.plan.timezone }} />
						{#if endLabel}
							<Field label="Zone at the end" readonly={locked} value={item.end_timezone ?? ''} onsave={orNull('end_timezone')} input={{ list: 'time-zones', placeholder: item.timezone ?? view.plan.timezone }} />
						{/if}
					</div>
				{/if}
			</div>
		{/if}

		{#if item.kind !== 'note' && (!locked || item.location || item.destination)}
			<div class="group">
				{#if !locked || item.location || item.destination}
					<div class={{ two: item.kind === 'transport' }}>
						{#if !locked || item.location}
							<Field label={item.kind === 'transport' ? 'From' : 'Address or area'} readonly={locked} value={item.location} onsave={text('location')} />
						{/if}
						{#if item.kind === 'transport' && (!locked || item.destination)}
							<Field label="To" readonly={locked} value={item.destination} onsave={text('destination')} />
						{/if}
					</div>
				{/if}
			</div>
		{/if}

		{#if item.kind !== 'note' && (!locked || item.cost_minor !== null || item.state !== 'unverified')}
			<div class="group">
					<div class="cost">
						<Field label="Cost" value={editMoney(item.cost_minor, item.currency)} onsave={saveCost} input={{ inputmode: 'decimal', placeholder: 'Unknown' }} />
						<Field label="Currency" value={item.currency} onsave={saveCurrency} input={{ maxlength: 3, autocapitalize: 'characters', spellcheck: false }} />
						<div class="field">
							<label for="{uid}-state">Status</label>
							<select id="{uid}-state" class="input select" value={pendingState ?? item.state} onchange={(e) => chooseState(e.currentTarget.value as State)}>
								{#each STATES as state (state)}<option value={state}>{STATE_LABELS[state]}</option>{/each}
							</select>
						</div>
					</div>
				{#if item.source_ids.length}
					<ul class="lines" role="list">
						{#each view.plan.sources.filter((s) => item.source_ids.includes(s.id)) as source (source.id)}
							{const link = $derived(sourceLink(source))}
							<li>
								<span class="muted small">Source</span>
								{#if link}<a href={link} rel="noreferrer">{source.title}</a>{:else}<span>{source.title}</span>{/if}
							</li>
						{/each}
					</ul>
				{/if}
				{#if !locked && (pendingState || addsSource)}
					<form class="inline" onsubmit={addSource}>
						<p class="small">{pendingState ? `${STATE_LABELS[pendingState]} needs a source.` : 'Add a source.'}</p>
						{#if view.plan.sources.some((s) => !item.source_ids.includes(s.id))}
							<div class="field">
								<label for="{uid}-known">Known source</label>
								<select id="{uid}-known" name="known" class="input">
									<option value="">A new source</option>
									{#each view.plan.sources.filter((s) => !item.source_ids.includes(s.id)) as source (source.id)}<option value={source.id}>{source.title}</option>{/each}
								</select>
							</div>
						{/if}
						<div class="field"><label for="{uid}-source">Name</label><input id="{uid}-source" name="title" class="input" maxlength="200" placeholder="Booking email" autocomplete="off" /></div>
						<div class="field"><label for="{uid}-url">Link (optional)</label><input id="{uid}-url" name="url" class="input" maxlength="2000" inputmode="url" autocapitalize="none" autocomplete="off" /></div>
						<div class="actions">
							<button class="button primary">Add source</button>
							<button type="button" class="button quiet" onclick={() => { pendingState = undefined; addsSource = false; stateError = ''; }}>Cancel</button>
						</div>
					</form>
				{:else if !locked && item.source_ids.length}
					<div><button type="button" class="button quiet" onclick={() => (addsSource = true)}>Add another source</button></div>
				{/if}
				{#if stateError}<p class="problem small" role="alert">{stateError}</p>{/if}
			</div>
		{/if}

		{#if (Object.keys(EXTRAS) as Extra[]).some((e) => e !== 'zones' && shows(e))}
			<div class="group">
				{#if shows('booking')}<Field label="Booking code" readonly={locked} value={item.booking} onsave={text('booking')} input={{ spellcheck: false, autocapitalize: 'characters' }} />{/if}
				{#if shows('directions')}<Field label="Directions" long readonly={locked} value={item.directions} onsave={text('directions')} />{/if}
				{#if shows('notes')}<Field label="Note" long readonly={locked} value={item.notes} onsave={text('notes')} />{/if}
				{#if shows('links')}
					{#if item.links.length}
						<ul class="lines" role="list">
							{#each item.links as link, i (i)}
								<li>
									<a href={link.url} rel="noreferrer">{link.title}</a>
									{#if !locked}
										<button type="button" class="button icon" aria-label="Remove the link {link.title}" onclick={() => planner.change('Link removed', [{ type: 'update_item', item_id: itemId, changes: { links: item.links.filter((_, n) => n !== i) } }])}><Icon name="close" /></button>
									{/if}
								</li>
							{/each}
						</ul>
					{/if}
					{#if !locked}
						<form class="link" onsubmit={addLink}>
							<label class="visually-hidden" for="{uid}-link">New link</label>
							<input id="{uid}-link" name="url" class="input" inputmode="url" autocapitalize="none" autocomplete="off" maxlength="2000" placeholder="Paste a link" />
							<button class="button">Add</button>
						</form>
					{/if}
				{/if}
			</div>
		{/if}

		{#if locked}<OwnValues custom={view.plan.custom} values={item.fields} />
		{:else}
			<div class="group"><OwnFields {planner} place={fieldsPlace(view.plan, item)} where={`everything of the kind ${itemKindName(view.plan, item)} in this trip`} values={item.fields} of={{ item_id: itemId }} /></div>
		{/if}

		{#if !locked}
			{const rest = $derived((Object.keys(EXTRAS) as Extra[]).filter((e) => !shows(e) && (e !== 'zones' || item.kind !== 'note')))}
			{#if rest.length}
				<p class="extras">
					{#each rest as extra (extra)}
						<button type="button" class="button" onclick={() => (opened = [...opened, extra])}><Icon name="plus" />{EXTRAS[extra]}</button>
					{/each}
				</p>
			{/if}

			{const own = $derived(ownKind(view.plan, item))}
			<fieldset class="kinds">
				<legend class="visually-hidden">Kind</legend>
				{#each KINDS as kind (kind)}
					<label>
						<input type="radio" name="{uid}-kind" checked={item.kind === kind && !own} onchange={() => setKind(kind)} />
						<Icon name={kind} /><span>{KIND_LABELS[kind]}</span>
					</label>
				{/each}
				{#each view.plan.custom.kinds.filter((k) => !k.removed || k === own) as kind (kind.id)}
					<label>
						<input type="radio" name="{uid}-kind" checked={kind === own} onchange={() => setKind(kind.like, kind)} />
						<Icon name={kind.icon} /><span class="cut">{kind.name}</span>
					</label>
				{/each}
			</fieldset>
			{#if kindForm}
				{#key kindForm}<OwnKindForm {planner} kind={kindForm === 'change' ? own : undefined} more={(kind) => [{ type: 'update_item', item_id: itemId, changes: kindChanges(kind.like, kind) }]} onclose={() => (kindForm = undefined)} />{/key}
			{:else}
				<p class="kindlinks">
					<button type="button" class="button quiet" onclick={() => (kindForm = 'new')}>Own kind</button>
					{#if own && !own.removed}<button type="button" class="button quiet" onclick={() => (kindForm = 'change')}>Change this kind</button>{/if}
				</p>
			{/if}
			<div class="group">
				{#if item.alternative_to === null}
					<div class="move">
						<div class="field">
							<label for="{uid}-day">Day</label>
							<select id="{uid}-day" class="input select" value={day.id} onchange={(e) => moveTo(e.currentTarget.value)}>
								{#each view.plan.days as d, i (d.id)}
									<option value={d.id}>{d.date ? shortDay(d.date) : `Day ${i + 1}`}{d.title ? `, ${d.title}` : ''}</option>
								{/each}
							</select>
						</div>
						<button type="button" class="button icon" aria-label="Move earlier" disabled={at <= 0} onclick={() => step(-1)}><Icon name="up" /></button>
						<button type="button" class="button icon" aria-label="Move later" disabled={at < 0 || at >= siblings.length - 1} onclick={() => step(1)}><Icon name="down" /></button>
					</div>
				{/if}
				<div class="actions">
					{#if item.alternative_to !== null}
						<button type="button" class="button primary" onclick={() => planner.change('Alternative chosen', [{ type: 'choose_item', item_id: itemId }])}>Use this one</button>
						<button type="button" class="button" onclick={() => oncompare(item.alternative_to!)}>Compare</button>
					{:else}
						{#if alternatives.length}<button type="button" class="button" onclick={() => oncompare(item.id)}>Compare {alternatives.length + 1} options</button>{/if}
						{#if item.kind !== 'note'}<button type="button" class="button quiet" onclick={addAlternative}>Add an alternative</button>{/if}
					{/if}
					<button type="button" class="button danger" onclick={remove}>Remove</button>
				</div>
			</div>
		{/if}
	</div>
{/if}

<style>
	.panel {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1.5rem;
	}
	.title {
		font-size: 1.375rem;
		font-weight: 660;
		letter-spacing: -0.02em;
		line-height: 1.25;
	}
	.title p {
		font-weight: 400;
		letter-spacing: 0;
	}
	.group {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	.kinds {
		display: grid;
		grid-template-columns: repeat(4, minmax(0, 1fr));
		gap: 0.125rem;
		margin: 0;
		padding: 0.1875rem;
		border: 0;
		border-radius: 0.625rem;
		background: var(--fill);
	}
	.kinds label {
		position: relative;
		display: grid;
		justify-items: center;
		align-content: center;
		gap: 0.125rem;
		min-height: 3rem;
		border-radius: 0.5rem;
		color: var(--muted);
		font-size: 0.75rem;
		font-weight: 500;
		cursor: pointer;
	}
	.kinds input {
		position: absolute;
		inset: 0;
		margin: 0;
		opacity: 0;
		cursor: pointer;
	}
	.kinds label:has(:checked) {
		background: var(--surface);
		box-shadow: 0 1px 3px rgb(0 0 0 / 0.12);
		color: var(--accent);
	}
	.kinds label:has(:focus-visible) {
		outline: 2px solid var(--accent);
	}
	.cut {
		overflow: hidden;
		max-width: 100%;
		text-overflow: ellipsis;
		white-space: nowrap;
	}
	.kinds label {
		grid-template-columns: minmax(0, 1fr);
	}
	.kindlinks {
		display: flex;
		flex-wrap: wrap;
		margin: -1.25rem 0 0 -0.875rem;
	}
	.times {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(6.75rem, 1fr));
		gap: 0.5rem;
	}
	.two {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.5rem;
	}
	.cost {
		display: grid;
		grid-template-columns: minmax(0, 1fr) 4.25rem minmax(0, 1.4fr);
		gap: 0.5rem;
	}
	.select {
		border-color: transparent;
		background: var(--fill);
	}
	.lines {
		display: grid;
		gap: 0.25rem;
	}
	.lines li {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: var(--target);
		overflow-wrap: anywhere;
	}
	.lines a {
		flex: 1;
	}
	.inline {
		display: grid;
		gap: 0.75rem;
		padding: 0.875rem;
		border-radius: var(--radius);
		background: var(--fill);
	}
	.link {
		display: flex;
		gap: 0.5rem;
	}
	.extras,
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.extras .button {
		padding-inline: 0.625rem 0.75rem;
		color: var(--muted);
		font-size: 0.875rem;
	}
	.extras :global(svg) {
		width: 1rem;
		height: 1rem;
	}
	.move {
		display: flex;
		align-items: end;
		gap: 0.25rem;
	}
	.move .field {
		flex: 1;
	}
	.problem {
		color: var(--danger);
	}
</style>
