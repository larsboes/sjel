<script lang="ts">
	import { untrack } from 'svelte';
	import { contentOf, STATE_NAMES } from '#lib/finance-ideas.js';
	import type { Idea, IdeaContent } from '#lib/server/finance/ideas.js';
	import Sheet from '#lib/trips/ui/Sheet.svelte';

	let { idea, kept, themes, busy, problem, save, remove, onclose }: {
		/** Null for a new one. */
		idea: Idea | null;
		/** What was typed before the sheet closed without a save. */
		kept: Partial<IdeaContent>;
		themes: { key: string; name: string }[];
		busy: boolean;
		problem: string;
		/** The fields that differ from the idea when the sheet opened. So a second try keeps what another device changed elsewhere. */
		save: (changes: Partial<IdeaContent>) => void;
		remove: () => void;
		onclose: (unsaved: Partial<IdeaContent>) => void;
	} = $props();

	const WORDS = [
		['why', 'Why it could fit'],
		['against', 'What speaks against it'],
		['wrong', 'What would prove me wrong']
	] as const;
	// What was typed stays when the page loads again.
	const opened = untrack(() => contentOf(idea));
	let draft = $state<IdeaContent>(untrack(() => ({ ...opened, ...kept })));
	const changes = () => Object.fromEntries(Object.entries(draft).filter(([key, value]) => value !== opened[key as keyof IdeaContent])) as Partial<IdeaContent>;
	const gone = $derived(draft.theme && !themes.some((t) => t.key === draft.theme));

	function submit(event: SubmitEvent) {
		event.preventDefault();
		save(changes());
	}
</script>

<Sheet title={idea ? 'Change the idea' : 'New idea'} onclose={() => onclose(changes())}>
	<form onsubmit={submit}>
		<div class="field"><label for="idea-name">Name</label><input id="idea-name" class="input" required maxlength="80" autocomplete="off" bind:value={draft.name} /></div>
		<fieldset class="field">
			<legend class="label">State</legend>
			<div class="segments">
				{#each Object.entries(STATE_NAMES) as [value, label] (value)}
					<label><input type="radio" name="state" {value} bind:group={draft.state} />{label}</label>
				{/each}
			</div>
		</fieldset>
		<div class="field">
			<label for="idea-theme">Measured as</label>
			<select id="idea-theme" class="input" bind:value={draft.theme}>
				<option value="">Not measured</option>
				{#if gone}<option value={draft.theme}>{draft.theme}</option>{/if}
				{#each themes as t (t.key)}<option value={t.key}>{t.name}</option>{/each}
			</select>
		</div>
		{#each WORDS as [key, label] (key)}
			<div class="field"><label for="idea-{key}">{label}</label><textarea id="idea-{key}" class="input" rows="2" maxlength="2000" bind:value={draft[key]}></textarea></div>
		{/each}
		<div class="field">
			<label for="idea-note">Link to a note</label>
			<input id="idea-note" class="input" autocomplete="off" autocapitalize="none" spellcheck="false" maxlength="2000" pattern="(https|obsidian)://.+" title="Starts with https:// or obsidian://" bind:value={draft.note} />
		</div>
		{#if problem}<p class="notice" role="alert">{problem}</p>{/if}
		<div class="actions">
			<button class="button primary" disabled={busy}>Save</button>
			{#if idea}<button type="button" class="button danger" disabled={busy} onclick={remove}>Remove</button>{/if}
		</div>
	</form>
</Sheet>

<style>
	form {
		display: flex;
		flex-direction: column;
		gap: 1rem;
	}
	fieldset {
		margin: 0;
		padding: 0;
		border: 0;
	}
	legend {
		margin-bottom: 0.25rem;
		padding: 0;
	}
	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
</style>
