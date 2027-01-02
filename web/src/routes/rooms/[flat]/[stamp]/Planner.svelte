<script module lang="ts">
	import type { Look } from './scene.js';

	type View = 'plan' | Look;
	/** Another layout keeps the view. Only the browser writes it. */
	let lastView: { scan: string; view: View } | null = null;
</script>

<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { goto, refreshAll } from '$app/navigation';
	import { tintsOf } from '../../compare.js';
	import { changesOf, compareGaps, freePlace, gapWords, normal, problems, snap, type Piece, type Point } from '../../plan.js';
	import { ceilingHeight, changedIn, headroom, heightWarning, troublesOf } from '../../space.js';
	import { WALK, wallPlaces, type WallPlace } from '../../places.js';
	import { when } from '../../when.js';
	import PlanView from './PlanView.svelte';
	import Room3D from './Room3D.svelte';
	import type { PageData } from './$types.js';

	let { data }: { data: PageData } = $props();
	const base = $derived(`/rooms/${encodeURIComponent(data.flat)}/${data.stamp}`);
	const start = untrack(() => data.layout?.pieces ?? data.plan.pieces);

	let pieces = $state.raw<Piece[]>(start);
	/** The states before and after this one. */
	let past = $state.raw<Piece[][]>([]);
	let future = $state.raw<Piece[][]>([]);
	/** The state when the drag began, so that a whole drag is one step. */
	let held: Piece[] | null = null;
	let selected = $state('');
	let name = $state(untrack(() => data.layout?.name ?? ''));
	let revision = $state(untrack(() => data.layout?.revision ?? 0));
	let saved = $state(JSON.stringify(changesOf(start, untrack(() => data.plan.pieces))));
	let view = $state<{ nudgeOf: (way: Point) => Point }>();
	let shown = $state<View>(untrack(() => {
		// The trained photos come first, as on the Mac. A scan without them has only the model and the plan.
		const previous = lastView?.scan === base ? lastView.view : null;
		if (data.splat) return previous ?? 'photo';
		return previous === 'plan' ? 'plan' : 'model';
	}));
	const VIEWS = $derived<[View, string][]>([
		...(data.splat ? ([['photo', 'Splat'], ['both', 'Overlay']] as [View, string][]) : []),
		['model', 'Model'],
		['plan', 'Plan']
	]);
	/** The room covers the whole window. */
	let large = $state(false);
	let room = $state<HTMLDivElement>();
	const here = $derived(pieces.filter((p) => !p.away));
	function show(next: View) {
		shown = next;
		lastView = { scan: base, view: next };
	}
	let message = $state('');
	let problem = $state('');
	let busy = $state(false);
	let deleting = $state(false);

	const content = $derived(changesOf(pieces, data.plan.pieces));
	const dirty = $derived(JSON.stringify(content) !== saved);
	const current = $derived(pieces.find((p) => p.id === selected && !p.away));
	const ceiling = $derived(ceilingHeight(data.space));
	const above = (piece: Piece) => headroom(piece, data.space, ceiling);

	const troubles = $derived(troublesOf(pieces, data.plan, data.space));
	const changed = $derived(changedIn(pieces, data.plan.pieces));
	const tints = $derived(tintsOf(data.things));
	/** Another layout says more than the scan. */
	const beside = $derived(data.layouts.find((l) => l.id !== data.layout?.id)?.id ?? (data.layout ? 'scan' : ''));
	const warnings = $derived(troubles.filter((t) => changed.has(t.id)));
	const wrong = $derived(new Set(warnings.map((t) => t.id)));
	const otherWarnings = $derived(warnings.filter((t) => t.id !== selected));
	const free = $derived(current ? gapWords(current, data.plan, pieces) : []);
	/** Something flat, such as a rug, belongs in the room and not at a wall. */
	const FLAT = 0.2;
	const atWalls = (piece: Piece) => (piece.h > 0 && piece.h < FLAT ? null : wallPlaces(piece, data.space, pieces));
	const places = $derived(current?.added ? atWalls(current) : null);
	const isAt = (piece: Piece, { x, y, turn }: WallPlace) => Math.hypot(piece.x - x, piece.y - y) < 0.02 && Math.abs(normal(piece.turn - turn)) < 1;
	const putAt = (id: string, { x, y, turn }: WallPlace) => step(edit(id, (p) => tidy({ ...p, x, y, turn })));
	let alternative = $state('');
	const other = $derived(data.things.find((t) => t.id === alternative));
	// Keep the anchor and rotation. Comparing never touches the draft or its undo history.
	const comparison = $derived(current && other && other.id !== current.item
		? { ...current, added: true, label: other.name, w: other.w, d: other.d, h: other.h }
		: null);
	$effect(() => {
		void selected;
		alternative = '';
	});
	const away = $derived(pieces.filter((p) => p.away));

	// An unsaved plan survives a reload or a closed app. It stays in this browser.
	const store = untrack(() => `sjel-room:${data.flat}/${data.stamp}/${data.layout?.id ?? ''}`);
	let restored = $state(false);
	let ready = $state(false);
	onMount(() => {
		try {
			const draft = JSON.parse(localStorage.getItem(store) ?? 'null') as { revision: number; pieces: Piece[] } | null;
			if (draft && JSON.stringify(changesOf(draft.pieces, data.plan.pieces)) !== saved) {
				pieces = draft.pieces;
				revision = draft.revision;
				restored = true;
			}
		} catch {
			localStorage.removeItem(store);
		}
		ready = true;
	});
	$effect(() => {
		if (!ready) return;
		if (dirty) localStorage.setItem(store, JSON.stringify({ revision, pieces }));
		else localStorage.removeItem(store);
	});

	function step(next: Piece[]) {
		past = [...past.slice(-99), pieces];
		future = [];
		pieces = next;
		message = '';
	}
	const edit = (id: string, change: (p: Piece) => Piece) => pieces.map((p) => (p.id === id ? change(p) : p));
	function undo() {
		const last = past.at(-1);
		if (!last) return;
		future = [pieces, ...future];
		past = past.slice(0, -1);
		pieces = last;
	}
	function redo() {
		const [next, ...rest] = future;
		if (!next) return;
		past = [...past, pieces];
		future = rest;
		pieces = next;
	}
	const toMillimetres = (n: number) => Math.round(n * 1000) / 1000;
	const tidy = (p: Piece): Piece => ({ ...p, x: toMillimetres(p.x), y: toMillimetres(p.y) });

	function drag(id: string, to: Point) {
		held ??= pieces;
		pieces = edit(id, (p) => tidy(snap({ ...p, ...to }, data.plan.walls, pieces)));
	}
	function drop() {
		if (!held) return;
		past = [...past.slice(-99), held];
		future = [];
		held = null;
		message = '';
	}
	const nudge = (id: string, by: Point) => step(edit(id, (p) => tidy({ ...p, x: p.x + by.x, y: p.y + by.y })));
	const turn = (id: string, by: number) => step(edit(id, (p) => ({ ...p, turn: normal(p.turn + by) })));
	function takeOut(piece: Piece) {
		step(piece.added ? pieces.filter((p) => p.id !== piece.id) : edit(piece.id, (p) => ({ ...p, away: true })));
		selected = '';
	}
	function putBack(id: string) {
		step(edit(id, (p) => ({ ...p, away: false })));
		selected = id;
	}

	// Trying something out.
	// A link from Gear never changes an existing draft until the owner places the item.
	const trial = $derived(data.things.find((t) => t.id === data.trial));
	const placed = $derived(trial && here.find((piece) => piece.item === trial.id));
	function tryItem() {
		if (!trial) return;
		show('plan');
		if (placed) selected = placed.id;
		else {
			thing = 'i' + trial.id;
			addThing();
		}
	}
	let thing = $state('');
	let own = $state({ label: '', w: '', d: '' });
	const metres = (text: string | number) => Number(String(text).replace(',', '.')) / 100;
	const ownReady = $derived(metres(own.w) >= 0.01 && metres(own.w) <= 20 && metres(own.d) >= 0.01 && metres(own.d) <= 20);
	function add(piece: Pick<Piece, 'label' | 'item' | 'w' | 'd' | 'h'>) {
		const id = `added-${crypto.randomUUID()}`;
		const fresh = { ...piece, id, x: 0, y: 0, turn: 0, away: false, added: true };
		const wall = atWalls(fresh)?.find((p) => !p.blockers.length);
		const at = wall ? { ...fresh, x: wall.x, y: wall.y, turn: wall.turn } : freePlace(fresh, data.plan, pieces);
		step([...pieces, tidy(at)]);
		selected = id;
	}
	function addThing() {
		const [kind, id] = [thing.slice(0, 1), thing.slice(1)];
		const found = kind === 'i' ? data.things.find((t) => t.id === id) : data.plan.unplaced.find((t) => t.id === id);
		if (!found) return;
		add({ label: 'name' in found ? found.name : found.label, item: kind === 'i' ? id : '', w: found.w, d: found.d, h: found.h });
		thing = '';
	}
	function addOwn(event: SubmitEvent) {
		event.preventDefault();
		if (!ownReady) return;
		add({ label: own.label.trim().slice(0, 200) || 'New piece', item: '', w: metres(own.w), d: metres(own.d), h: 0 });
		own = { label: '', w: '', d: '' };
	}

	async function send(method: string, path: string, body: unknown): Promise<{ id: string; revision: number } | null> {
		busy = true;
		problem = '';
		message = '';
		try {
			const response = await fetch(path, {
				method,
				headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
				body: JSON.stringify(body)
			});
			const answer = (await response.json().catch(() => ({}))) as { id: string; revision: number; error?: string };
			if (response.ok) return answer;
			problem = answer.error ?? 'This was not saved.';
		} catch {
			problem = 'No connection. Your changes stay in this browser.';
		} finally {
			busy = false;
		}
		return null;
	}
	async function save(asNew: boolean) {
		const sent = JSON.stringify(content);
		const body = { name, content };
		if (data.layout && !asNew) {
			const answer = await send('PUT', `/api/rooms/layouts/${data.layout.id}`, { ...body, revision });
			if (!answer) return;
			({ revision } = answer);
			saved = sent;
			message = 'Saved.';
			await refreshAll();
			return;
		}
		const answer = await send('POST', '/api/rooms/layouts', { ...body, flat: data.flat, stamp: data.stamp });
		if (!answer) return;
		localStorage.removeItem(store);
		ready = false;
		await goto(`${base}?layout=${answer.id}`, { reset: false });
	}
	async function remove() {
		if (!data.layout || !(await send('DELETE', `/api/rooms/layouts/${data.layout.id}`, { revision }))) return;
		localStorage.removeItem(store);
		ready = false;
		await goto(base);
	}
	function discard() {
		step(start);
		restored = false;
		revision = data.layout?.revision ?? 0;
	}

	function keydown(event: KeyboardEvent) {
		if (event.key === 'Escape' && large) large = false;
		if (!(event.metaKey || event.ctrlKey) || (event.target as Element).closest('input, select')) return;
		const { key: pressed, shiftKey } = event;
		if (pressed.toLowerCase() !== 'z') return;
		event.preventDefault();
		if (shiftKey) redo();
		else undo();
	}
	const ARROWS: [string, Point, string][] = [
		['left', { x: -0.05, y: 0 }, 'M19 12H5m6-6-6 6 6 6'],
		['up', { x: 0, y: -0.05 }, 'M12 19V5m-6 6 6-6 6 6'],
		['down', { x: 0, y: 0.05 }, 'M12 5v14m-6-6 6 6 6-6'],
		['right', { x: 0.05, y: 0 }, 'M5 12h14m-6-6 6 6-6 6']
	];
	const size = (p: { w: number; d: number }) => `${Math.round(p.w * 100)} × ${Math.round(p.d * 100)} cm`;
	const found = $derived(troubles.find((t) => t.id === selected)?.found ?? []);
	const pieceGear = $derived(current ? data.gear.filter((g) => g.pieceId === current.id || (current.item && g.id === current.item)) : []);
	const pieceTasks = $derived(
		pieceGear.length
			? data.roomTasks.filter((t) => pieceGear.some((g) => g.name.toLowerCase() === t.matched.toLowerCase()))
			: []
	);
</script>

<svelte:head><title>{data.layout?.name ?? data.flat} · Rooms · Sjel</title></svelte:head>
<svelte:window onkeydown={keydown} />

<div class="head" data-wide>
	<div>
		<p><a class="back" href="/rooms">Rooms</a></p>
		<h1>{data.layout?.name ?? data.flat}</h1>
		<p class="muted small">{data.layout ? `${data.flat}, scan` : 'Scan'} of {when(data.stamp)}</p>
	</div>
	{#if past.length || future.length}
		<div class="steps">
			<button class="button" onclick={undo} disabled={!past.length}>Undo</button>
			<button class="button" onclick={redo} disabled={!future.length}>Redo</button>
		</div>
	{/if}
	<!-- Side by side shows what is saved. -->
	{#if beside && !dirty}
		<a class="button" href="{base}?{new URLSearchParams({ ...(data.layout && { layout: data.layout.id }), with: beside })}">Side by side</a>
	{/if}
</div>

{#if data.trial && (!placed || selected !== placed.id)}
	<div class="row" data-wide>
		{#if trial}
			<button class="button primary" onclick={tryItem} disabled={!ready}>
				{placed ? 'Find' : 'Place'} {trial.name} · {size(trial)}
			</button>
		{:else}
			<p role="status">This item is no longer available with a width and depth.</p>
			<a class="small" href={base}>Dismiss</a>
		{/if}
	</div>
{/if}

<div class="planner">
	<div bind:this={room} class={['room', { large }]}>
		<fieldset class="segments">
			<legend class="visually-hidden">View of the room</legend>
			{#each VIEWS as [key, label] (key)}
				<label><input type="radio" name="view" value={key} checked={shown === key} onchange={() => show(key)} />{label}</label>
			{/each}
		</fieldset>
		<button class="button icon size" aria-pressed={large} aria-label={large ? 'Show the page again' : 'Fill the window'} onclick={() => (large = !large)}>
			<svg viewBox="0 0 24 24" aria-hidden="true"><path d={large ? 'M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5' : 'M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5'} /></svg>
		</button>
		{#if shown === 'plan'}
			<PlanView
				bind:this={view}
				plan={data.plan}
				{comparison}
				places={comparison || !current ? [] : (places ?? []).map((p) => ({ ...current, ...p }))}
				{pieces}
				{selected}
				{wrong}
				onselect={(id) => (selected = id)}
				ondrag={drag}
				ondrop={drop}
				onnudge={nudge}
				onturn={turn}
			/>
		{:else}
			<Room3D
				bind:this={view}
				space={data.space}
				{pieces}
				{selected}
				{changed}
				{wrong}
				{tints}
				look={shown}
				splat={data.splat ? `${base}/splat?v=${data.splat.source}` : ''}
				start={data.splat?.start ?? null}
				onselect={(id) => (selected = id)}
				ondrag={drag}
				ondrop={drop}
			/>
		{/if}
	</div>

	<div class="side">
		{#if restored}
			<p class="small" role="status">
				Your unsaved changes are back. <button class="button quiet" onclick={discard}>Discard them</button>
			</p>
		{/if}

		{#if current}
			<section class="panel block">
				<h2>{current.label}</h2>
				<p class="muted small">
					{size(current)}{#if current.item}. <a href="/gear/{encodeURIComponent(current.item)}">Open the item</a>{/if}
				</p>
				{#if !comparison}
					{const gap = $derived(above(current))}
					<p class="small number">
						{#if !current.h}Height unknown
						{:else}{Math.round(current.h * 100)} cm tall{#if gap === null} · Ceiling unknown{:else if !heightWarning(gap)} · About {gap} cm to ceiling{/if}
						{/if}
					</p>
				{/if}
				{#if free.length && !comparison}<p class="small number">Free: {free.join(', ')}</p>{/if}
				{#each found as text (text)}<p class="warning small">{text}</p>{/each}
				{#if places && !comparison}
					{const blocked = $derived(places.some((p) => p.blockers.length))}
					<div class="places" role="group" aria-labelledby="places-title">
						<h3 id="places-title">{blocked ? 'No free wall. It fits if you move:' : places.length ? 'Free along a wall' : 'No free wall'}</h3>
						{#each places as p, i (i)}
							<button class="chip" aria-pressed={isAt(current, p)} onclick={() => putAt(current.id, p)}>
								<span class="number">{i + 1}</span>
								{blocked ? p.blockers.join(' and ') : p.near ? `Near ${p.near}` : 'Free wall'}
								<span class="muted number">{p.front.toFixed(2)} m in front</span>
							</button>
						{:else}
							<p class="muted small">Each wall is too short, or has a door, a window, something fixed or more than two pieces in the way.</p>
						{/each}
					</div>
				{/if}
				{#if data.things.some((t) => t.id !== current.item)}
					<details ontoggle={(e) => { if (!e.currentTarget.open) alternative = ''; }}>
						<summary>Compare at this spot</summary>
						<select class="input" aria-label="Compare furniture" bind:value={alternative}>
							<option value="">Choose an item or wish…</option>
							{#each data.things.filter((t) => t.id !== current.item) as t (t.id)}
								<option value={t.id}>{t.name} · {size(t)}</option>
							{/each}
						</select>
						{#if comparison}
							{const issues = $derived(problems(comparison, data.plan, pieces))}
							{const warning = $derived(heightWarning(above(comparison)))}
							{const gaps = $derived(compareGaps(current, comparison, data.plan, pieces))}
							<div class="small comparison" role="status">
								<p><strong>{size(comparison)}</strong> · {issues.length ? issues.join(', ') : 'No overlap detected in the plan'}</p>
								<table class="number">
									<thead><tr><th>Gap (cm)</th><th>Now</th><th>New</th></tr></thead>
									<tbody>
										{#each gaps as gap (gap.side)}
											<tr>
												<th scope="row">{gap.side}</th>
												{#each [gap.before, gap.after] as cm, i (i)}
													<td class={{ warning: cm != null && cm < 0 }}>{cm ?? '—'}</td>
												{/each}
											</tr>
										{/each}
										<tr>
											<th scope="row">Ceiling (est.)</th>
											{#each [current, comparison] as piece, i (i)}
												{const cm = $derived(above(piece))}
												<td class={{ warning: cm != null && cm <= 5 }}>{cm ?? '—'}</td>
											{/each}
										</tr>
									</tbody>
								</table>
								{#if warning}<p class="warning">{warning}</p>{/if}
								<p class="muted">
									{#if !comparison.h}New height unknown.{:else}New item stands {Math.round(comparison.h * 100)} cm tall on the floor.{/if}
									{#if ceiling === null}No reliable ceiling estimate.{:else}Wall height ≈ {Math.round(ceiling * 100)} cm.{/if}
								</p>
								<p class="muted">Allow {WALK * 100} cm where you walk. Gaps are measured from each side’s centre on the plan.</p>
								{#if shown === 'plan'}<p>Dashed outline · {comparison.label}</p>
								{:else}<button class="button quiet" onclick={() => { show('plan'); room?.scrollIntoView({ block: 'center' }); }}>See outline on plan</button>{/if}
							</div>
						{/if}
					</details>
				{/if}
				<div class="moves">
					<div class="arrows" role="group" aria-label="Move by 5 centimetres">
						{#each ARROWS as [way, by, icon] (way)}
							<button class="button icon" aria-label="Move {way}" onclick={() => view && nudge(current.id, view.nudgeOf(by))}>
								<svg viewBox="0 0 24 24" aria-hidden="true"><path d={icon} /></svg>
							</button>
						{/each}
					</div>
					<button class="button" aria-label="Turn left by 15 degrees" onclick={() => turn(current.id, -15)}>−15°</button>
					<button class="button" aria-label="Turn right by 15 degrees" onclick={() => turn(current.id, 15)}>+15°</button>
					<button class="button" aria-label="Turn by 90 degrees" onclick={() => turn(current.id, 90)}>90°</button>
				</div>
				{#if pieceGear.length}
					<div class="stored">
						<h3>Stored here</h3>
						<ul role="list" class="gear-list">
							{#each pieceGear as g (g.id)}
								<li>
									<a href="/gear/{encodeURIComponent(g.id)}">{g.name}</a>
									{#if g.packing}
										<a class="chip small" href="/trips/{encodeURIComponent(g.packing.tripId)}">{g.packing.packed ? 'Packed' : 'Pack'} · {g.packing.tripTitle}</a>
									{/if}
								</li>
							{/each}
						</ul>
					</div>
				{/if}
				{#if pieceTasks.length}
					<div class="stored">
						<h3>Open tasks</h3>
						<ul role="list" class="gear-list">
							{#each pieceTasks as t (t.id)}
								<li>
									<a href="/tasks/{encodeURIComponent(t.id)}">{t.name}</a>
									{#if t.due}<span class="muted small number">{t.due}</span>{/if}
								</li>
							{/each}
						</ul>
					</div>
				{/if}
				<p class="buttons">
					<button class="button" onclick={() => (selected = '')}>Done</button>
					<button class="button danger" onclick={() => takeOut(current)}>{current.added ? 'Remove' : 'Put away'}</button>
				</p>
			</section>
		{:else}
			<section class="panel block">
				<h2>In the room <span class="muted number">{here.length}</span></h2>
				<p class="muted small">Choose a piece to move or turn it. The scan stays as it is.</p>
				<div class="pieces">
					{#each here as p (p.id)}
						<button class="chip" onclick={() => (selected = p.id)}>
							{p.label}{#if data.gear.some((g) => g.pieceId === p.id || (p.item && g.id === p.item))} <span class="muted">· {data.gear.filter((g) => g.pieceId === p.id || (p.item && g.id === p.item)).length}</span>{/if}
						</button>
					{/each}
				</div>
				{#if data.gear.length}
					<div class="stored">
						<h3>Gear in this room <span class="muted number">{data.gear.length}</span></h3>
						<ul role="list" class="gear-list">
							{#each data.gear as g (g.id)}
								<li>
									<a href="/gear/{encodeURIComponent(g.id)}">{g.name}</a>
									<span class="gear-meta">
										{#if g.pieceId && here.some((p) => p.id === g.pieceId)}
											<button type="button" class="link small" onclick={() => (selected = g.pieceId)}>Show piece</button>
										{/if}
										{#if g.packing}
											<a class="chip small" href="/trips/{encodeURIComponent(g.packing.tripId)}">{g.packing.packed ? 'Packed' : 'Pack'} · {g.packing.tripTitle}</a>
										{/if}
									</span>
								</li>
							{/each}
						</ul>
					</div>
				{/if}
				{#if data.roomTasks.length}
					<div class="stored">
						<h3>Open tasks <span class="muted number">{data.roomTasks.length}</span></h3>
						<ul role="list" class="gear-list">
							{#each data.roomTasks as t (t.id)}
								<li>
									<a href="/tasks/{encodeURIComponent(t.id)}">{t.name}</a>
									<span class="gear-meta">
										{#if t.due}<span class="muted small number">{t.due}</span>{/if}
										{#if t.matched !== data.flat}<span class="muted small">{t.matched}</span>{/if}
									</span>
								</li>
							{/each}
						</ul>
					</div>
				{/if}
			</section>
		{/if}

		{#if otherWarnings.length}
			<section class="panel block" aria-label="Problems">
				<h2>Does not fit yet</h2>
				<ul role="list">
					{#each otherWarnings as { id, label, found } (id)}
						<li><button class="link" onclick={() => (selected = id)}>{label}</button> <span class="warning small">{found.join(', ')}</span></li>
					{/each}
				</ul>
			</section>
		{/if}

		<section class="panel block">
			<h2>Try something</h2>
			{#if data.things.length || data.plan.unplaced.length}
				<div class="field">
					<label for="thing">A wish or an item with a size</label>
					<select id="thing" class="input" bind:value={thing} onchange={addThing}>
						<option value="">Choose…</option>
						{#each [['Wishlist', data.things.filter((t) => t.wish)], ['Owned', data.things.filter((t) => !t.wish)]] as const as [label, things] (label)}
							{#if things.length}
								<optgroup {label}>
									{#each things as t (t.id)}<option value="i{t.id}">{t.name}, {size(t)}</option>{/each}
								</optgroup>
							{/if}
						{/each}
						{#if data.plan.unplaced.length}
							<optgroup label="Measured, but without a place in the scan">
								{#each data.plan.unplaced.filter((u) => u.w && u.d) as u (u.id)}<option value="s{u.id}">{u.label}, {size(u)}</option>{/each}
							</optgroup>
						{/if}
					</select>
				</div>
			{/if}
			<details>
				<summary>Another size</summary>
				<form class="own" onsubmit={addOwn}>
					<div class="field wide"><label for="own-name">Name</label><input id="own-name" class="input" maxlength="200" autocomplete="off" bind:value={own.label} /></div>
					<div class="field"><label for="own-w">Width in cm</label><input id="own-w" class="input" inputmode="decimal" autocomplete="off" bind:value={own.w} /></div>
					<div class="field"><label for="own-d">Depth in cm</label><input id="own-d" class="input" inputmode="decimal" autocomplete="off" bind:value={own.d} /></div>
					<button class="button" disabled={!ownReady}>Add</button>
				</form>
			</details>
		</section>

		{#if away.length}
			<section class="panel block">
				<h2>Put away</h2>
				<ul role="list">
					{#each away as p (p.id)}
						<li class="gone"><span>{p.label}</span><button class="button quiet" aria-label="Put {p.label} back" onclick={() => putBack(p.id)}>Put back</button></li>
					{/each}
				</ul>
			</section>
		{/if}

		<section class="panel block">
			<h2>Layout</h2>
			<div class="field">
				<label for="layout-name">Name</label>
				<input id="layout-name" class="input" maxlength="200" autocomplete="off" bind:value={name} />
			</div>
			<p class="buttons">
				<button class="button primary" disabled={busy || !name.trim() || (Boolean(data.layout) && !dirty && name.trim() === data.layout?.name)} onclick={() => save(false)}>Save</button>
				{#if data.layout && name.trim() !== data.layout.name}
					<button class="button" disabled={busy || !name.trim()} onclick={() => save(true)}>Save as new</button>
				{/if}
				{#if data.layout && !deleting}
					<button class="button danger" onclick={() => (deleting = true)}>Delete…</button>
				{/if}
			</p>
			{#if deleting}
				<p class="buttons">
					<span>Delete this layout?</span>
					<button class="button danger" disabled={busy} onclick={remove}>Delete</button>
					<button class="button" onclick={() => (deleting = false)}>Keep</button>
				</p>
			{/if}
			<p class="small" role="status">{message || (dirty ? 'Not saved yet.' : '')}</p>
			{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
			{#if data.layouts.length}
				<ul class="layouts" role="list" aria-label="All layouts">
					{#if data.layout}<li><a href={base}>As scanned</a></li>{/if}
					{#each data.layouts.filter((l) => l.id !== data.layout?.id) as l (l.id)}<li><a href="{base}?layout={l.id}">{l.name}</a></li>{/each}
				</ul>
			{/if}
		</section>
	</div>
</div>

<style>
	.head {
		display: flex;
		flex-wrap: wrap;
		align-items: end;
		justify-content: space-between;
		gap: 0.75rem;
	}
	.back {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
		text-decoration: none;
	}
	.steps,
	.buttons {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}
	.planner {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		align-items: start;
		gap: 1.25rem;
		margin-top: -0.75rem;
	}
	@media (width >= 68rem) {
		.planner {
			grid-template-columns: minmax(0, 1fr) 20rem;
		}
	}
	.room {
		position: relative;
		min-width: 0;
	}
	/* The controls float on the room. */
	.segments,
	.size {
		position: absolute;
		z-index: 1;
		top: 0.75rem;
		background: var(--glass-strong);
		-webkit-backdrop-filter: blur(1.5rem) saturate(1.7);
		backdrop-filter: blur(1.5rem) saturate(1.7);
		box-shadow: var(--shadow);
	}
	.segments {
		left: 0.75rem;
		max-width: calc(100% - var(--target) - 2.25rem);
		min-width: 0;
		flex-wrap: wrap;
		margin: 0;
		border: 0;
	}
	.segments > label {
		padding-inline: clamp(0.375rem, 1.8vw, 0.8125rem);
	}
	.size {
		right: 0.75rem;
		border-radius: 50%;
	}
	.room.large {
		position: fixed;
		z-index: 6;
		inset: 0;
		background: var(--bg);
	}
	.room.large > :global(.stage) {
		height: 100%;
		border-radius: 0;
	}
	.room.large > :is(.segments, .size) {
		top: calc(0.75rem + env(safe-area-inset-top));
	}
	:global(html:has(.room.large)) {
		overflow: hidden;
	}
	.pieces {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.places {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.places > :is(h3, p) {
		width: 100%;
		margin: 0;
	}
	.places [aria-pressed='true'] {
		background: var(--accent-soft);
	}
	.places .chip,
	.pieces .chip {
		border: 0;
		color: inherit;
		font-family: inherit;
	}
	.side {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.75rem;
	}
	.comparison {
		display: grid;
		gap: 0.5rem;
		margin-top: 0.5rem;
	}
	table {
		width: 100%;
		text-align: end;
	}
	th:first-child {
		text-align: start;
	}
	tbody tr:last-child > * {
		border-top: 1px solid var(--line);
		padding-top: 0.3rem;
	}
	th[scope] {
		font-weight: normal;
		text-transform: capitalize;
	}
	.moves {
		display: flex;
		flex-wrap: wrap;
		gap: 0.375rem;
	}
	.arrows {
		display: flex;
		border-radius: var(--radius-small);
		background: var(--fill);
	}
	.warning {
		color: var(--danger);
	}
	.link {
		min-height: var(--target);
		padding: 0;
		border: 0;
		background: none;
		color: var(--accent);
		cursor: pointer;
	}
	summary {
		width: fit-content;
		color: var(--accent);
		line-height: var(--target);
		cursor: pointer;
	}
	.own {
		display: grid;
		grid-template-columns: repeat(2, minmax(0, 1fr));
		gap: 0.75rem;
	}
	.own .wide {
		grid-column: 1 / -1;
	}
	.gone {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}
	.layouts a {
		display: inline-flex;
		align-items: center;
		min-height: var(--target);
	}
	.stored {
		display: grid;
		gap: 0.375rem;
		padding-top: 0.75rem;
		border-top: 1px solid var(--line);
	}
	.stored h3 {
		font-size: 0.85rem;
		color: var(--muted);
	}
	.gear-list {
		display: grid;
		gap: 0.375rem;
	}
	.gear-list li {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.375rem;
	}
	.gear-meta {
		display: inline-flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.375rem;
	}
	.gear-list .chip {
		text-decoration: none;
		font-size: 0.75rem;
	}
</style>
