<script lang="ts">
	import { refreshAll } from '$app/navigation';
	import { send } from '#lib/records/send.js';

	const two = (n: number) => String(n).padStart(2, '0');
	/** The clock of this device, because the owner travels and the server does not. */
	const dayOf = (at: Date) => `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())}`;

	let words = $state('');
	let day = $state('');
	let busy = $state(false);
	let message = $state('');
	let today = $state('');
	/** The same one until it is saved, so that a second try of the same words never makes a second entry. */
	let id = crypto.randomUUID();
	$effect(() => {
		today = day = dayOf(new Date());
	});

	async function save(event: SubmitEvent) {
		event.preventDefault();
		if (busy || !words.trim()) return;
		busy = true;
		const now = new Date();
		const time = day === dayOf(now) ? `${two(now.getHours())}:${two(now.getMinutes())}` : '';
		const answer = await send<{ id: string }>('POST', '/api/journal', { id, day, time, text: words });
		if ('problem' in answer) {
			message = answer.problem;
			if (answer.stale) {
				// The list then shows the first version, where the owner can take it back.
				id = crypto.randomUUID();
				await refreshAll();
			}
		} else {
			id = crypto.randomUUID();
			words = message = '';
			day = dayOf(now);
			await refreshAll();
		}
		busy = false;
	}
</script>

<form class="panel" onsubmit={save}>
	<div class="field">
		<label for="entry">What do you want to remember?</label>
		<textarea class="input" id="entry" rows="3" maxlength="20000" bind:value={words} disabled={busy}></textarea>
	</div>
	<div class="foot">
		<div class="field"><label for="day">Day</label><input class="input" id="day" type="date" max={today} required bind:value={day} /></div>
		<button class="button primary" disabled={busy || !words.trim()}>Save entry</button>
	</div>
	{#if message}<p role="alert">{message}</p>{/if}
</form>

<style>
	form {
		display: grid;
		gap: 0.75rem;
	}
	textarea {
		min-height: 4lh;
		line-height: 1.5;
	}
	.foot {
		display: flex;
		flex-wrap: wrap;
		align-items: end;
		justify-content: space-between;
		gap: 0.75rem;
	}
</style>
