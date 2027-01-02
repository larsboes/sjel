<script lang="ts">
	import { page } from '$app/state';
	import { ZONE } from '#lib/overview-time.js';
	import type { Saved } from '#lib/life/saved.svelte.js';
	import type { TaskRow } from '#lib/server/overview/tasks.js';
	import { addDays, localTime, shortDay } from '#lib/trips/time.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';
	import { counted } from '#lib/ui/text.js';
	import { DAYS, MOVES, type Movable, type Move, type Values } from './moves.js';

	/** The quick changes of one task or of several. Each one saves all of them together, with one undo. */
	let { tasks, projects, saved, onclose }: { tasks: TaskRow[]; projects: string[]; saved: Saved; onclose: (changed: boolean) => void } = $props();
	const uid = $props.id();
	const today = localTime(Date.now(), ZONE).date;
	const one = $derived(tasks.length === 1 ? tasks[0] : undefined);
	/** The value that all of them have. */
	const common = (of: (task: TaskRow) => string) => (new Set(tasks.map(of)).size === 1 ? of(tasks[0]!) : '');
	const before = $derived({ day: common((t) => t.day ?? ''), project: common((t) => t.project) });
	let day = $derived(before.day);
	let project = $derived(before.project);
	const differs = $derived(day !== before.day || project.trim() !== before.project);
	const mixed = $derived(!before.project && tasks.some((t) => t.project));
	let changed = false;

	async function save(values: (task: Movable) => Values, done: string) {
		const what = one ? `“${one.title}”` : counted(tasks.length, 'task');
		changed = await saved.change('tasks', tasks.map((task) => ({ ...task.record!, values: values(task) })), `${done}: ${what}.`);
		if (changed) onclose(true);
	}
	const move = ({ values, done }: Move) => save((task) => values(task, today), done);
	const until = (date: string) => save(() => ({ due: date }), date ? shortDay(date) : 'Without a day');
	function submit(event: SubmitEvent) {
		event.preventDefault();
		const name = project.trim();
		const values = { ...(day === before.day ? {} : { due: day }), ...(name === before.project ? {} : { project: name }) };
		void save(() => values, name === before.project ? (day ? shortDay(day) : 'Without a day') : name || 'Without a project');
	}
</script>

{#snippet button(move_: Move, primary = false)}
	<button type="button" class={['button', { primary }]} disabled={saved.busy} onclick={() => move(move_)}>{move_.label}</button>
{/snippet}

<Sheet title={one?.title ?? counted(tasks.length, 'task')} onclose={() => changed || onclose(false)}>
	<div class="all">
		<div class="three" role="group" aria-label="List">
			{@render button(MOVES.now)}{@render button(MOVES.next)}{@render button(MOVES.later)}
		</div>
		<div class="three" role="group" aria-label="State">
			{@render button(MOVES.done)}{@render button(MOVES.idea)}{@render button(MOVES.cancel)}
		</div>
		<form onsubmit={submit}>
			<div class="field">
				<label for="{uid}-day">Due</label>
				<div class="three">
					{#each DAYS as { label, days } (days)}<button type="button" class="button" disabled={saved.busy} onclick={() => until(addDays(today, days))}>{label}</button>{/each}
				</div>
				<input id="{uid}-day" type="date" class="input" bind:value={day} />
			</div>
			<div class="field">
				<label for="{uid}-project">Project</label>
				<input id="{uid}-project" class="input" autocomplete="off" maxlength="200" list="{uid}-projects" placeholder={mixed ? 'Different ones' : 'None'} bind:value={project} />
				<datalist id="{uid}-projects">{#each projects as name (name)}<option value={name}></option>{/each}</datalist>
			</div>
			{#if saved.message && !saved.batch}<p class="notice" role="alert">{saved.message}</p>{/if}
			<div class="end">
				<button class="button primary" disabled={saved.busy || !differs}>Save</button>
				{#if one && one.href !== page.url.pathname}<a class="button quiet" href={one.href}>Open the task</a>{/if}
			</div>
		</form>
	</div>
</Sheet>

<style>
	.all,
	form {
		display: grid;
		grid-template-columns: minmax(0, 1fr);
		gap: 0.5rem;
	}
	form {
		gap: 1rem;
		margin-top: 0.75rem;
	}
	.field {
		gap: 0.5rem;
	}
	.three {
		display: grid;
		grid-template-columns: repeat(3, minmax(0, 1fr));
		gap: 0.5rem;
	}
	.three .button {
		min-height: 2.75rem;
		padding-inline: 0.5rem;
	}
	.end {
		display: flex;
		gap: 0.5rem;
	}
</style>
