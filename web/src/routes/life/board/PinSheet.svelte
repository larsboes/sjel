<script lang="ts">
	import AreaField from '#lib/life/AreaField.svelte';
	import type { Pin } from '#lib/server/life/views.js';
	import Icon from '#lib/trips/ui/Icon.svelte';
	import Sheet from '#lib/trips/ui/Sheet.svelte';

	type Props = {
		pin: Pin;
		goals: { id: string; name: string; next?: string; hasTarget: boolean }[];
		areas: string[];
		busy: boolean;
		problem: string;
		save: (values: Record<string, string>) => void;
		move: (x: number, y: number) => void;
		remove: () => void;
		makeGoal: () => void;
		onclose: () => void;
	};
	let { pin, goals, areas, busy, problem, save, move, remove, makeGoal, onclose }: Props = $props();
	/** What was typed stays over a reload. The other fields follow the pin. */
	type Words = Pick<Pin, 'why' | 'line' | 'area'>;
	const typed = $state<Partial<Words>>({});
	/** The pin when the typing began. A reload can bring newer words, and the owner must see what goes. */
	let seen = $state.raw<Words>();
	function type(key: keyof Words, value: string) {
		seen ??= { why: pin.why, line: pin.line, area: pin.area };
		typed[key] = value;
	}
	const why = $derived(typed.why ?? pin.why);
	const line = $derived(typed.line ?? pin.line);
	const area = $derived(typed.area ?? pin.area);
	const changed = $derived(why.trim() !== pin.why || line.trim() !== pin.line || area.trim().toLowerCase() !== pin.area);
	const newer = $derived((['line', 'why', 'area'] as const).filter((key) => seen && seen[key] !== pin[key]).map((key) => pin[key] || 'empty'));
	/** Without a drag, such as with VoiceOver. */
	const STEP = 40;
	const WAYS = [['left', 'Left', -STEP, 0], ['up', 'Up', 0, -STEP], ['down', 'Down', 0, STEP], ['right', 'Right', STEP, 0]] as const;
</script>

<Sheet title={pin.picture ? 'Picture' : pin.url ? 'Link' : 'Line'} {onclose}>
	<form onsubmit={(event) => { event.preventDefault(); save({ why, line, area }); }}>
		{#if pin.picture}<img src="/api/life/pictures/{pin.picture}" alt={pin.why} loading="lazy" decoding="async" />{/if}
		{#if pin.url}<p><a href={pin.url} target="_blank" rel="noreferrer">Open {URL.parse(pin.url)?.hostname}</a></p>{/if}
		{#if !pin.picture}<div class="field"><label for="edit-line">{pin.url ? 'Title' : 'Line'}</label><textarea id="edit-line" class="input" rows="2" bind:value={() => line, (value) => type('line', value)}></textarea></div>{/if}
		<div class="field"><label for="edit-why">Why, in one line</label><input id="edit-why" class="input" autocomplete="off" maxlength="500" bind:value={() => why, (value) => type('why', value)} /></div>
		<AreaField bind:value={() => area, (value) => type('area', value)} {areas} />
		{#if newer.length}<p class="small" role="status">Changed in the meantime: “{newer.join('”, “')}”.</p>{/if}
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
		<div class="actions">
			{#if changed}<button class="button primary" disabled={busy}>{newer.length ? 'Replace it' : 'Save'}</button>{:else}<button type="button" class="button primary" onclick={makeGoal}>Make a goal</button>{/if}
			<button type="button" class="button danger" disabled={busy} onclick={remove}>Remove</button>
		</div>
		{#if !changed}<a data-sveltekit-reload href="/explore?at=pin:{encodeURIComponent(pin.id)}">Connections</a>{/if}
		{#if !changed && goals.length}
			<ul class="rows" role="list">
				{#each goals as goal (goal.id)}
					<li>
						<a class="name" href="/life/goals/{goal.id}">{goal.name}</a>
						{#if goal.next}<p class="small muted">Next · {goal.next}</p>{/if}
					</li>
				{/each}
			</ul>
			{#if goals.some((goal) => goal.hasTarget)}<a href="/finance/investments#funding">Compare funding scenarios</a>{/if}
		{/if}
		<details>
			<summary class="muted">Move without dragging</summary>
			<div class="actions">
				{#each WAYS as [icon, label, x, y] (label)}<button type="button" class="button icon" aria-label="Move {label.toLowerCase()}" disabled={busy} onclick={() => move(x, y)}><Icon name={icon} /></button>{/each}
			</div>
		</details>
	</form>
</Sheet>

<style>
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 1rem;
	}
	img {
		justify-self: center;
		max-width: 100%;
		max-height: 48dvh;
		border-radius: 1.25rem;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
</style>
