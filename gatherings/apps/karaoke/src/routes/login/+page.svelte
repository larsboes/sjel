<script lang="ts">
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();
</script>

<svelte:head>
	<title>Passwort · PowerPoint Karaoke</title>
</svelte:head>

<main>
	<form method="POST">
		<p class="kicker">Deck-Bibliothek</p>
		<h1>PowerPoint Karaoke</h1>
		<p class="muted">Passwort eintragen, Deck aussuchen, fünf Minuten reden.</p>

		<input type="hidden" name="next" value={data.next} />
		<label class="field">
			<span>Passwort</span>
			<input
				name="password"
				type="password"
				autocomplete="current-password"
				autocapitalize="off"
				spellcheck="false"
				required
			/>
		</label>

		{#if form?.message}
			<p class="error" role="alert">{form.message}</p>
		{/if}
		{#if !data.configured}
			<p class="error" role="alert">
				Noch kein Passwort gesetzt: <code>npx wrangler secret put KARAOKE_KEY</code>, mindestens 12
				Zeichen.
			</p>
		{/if}

		<button class="btn" disabled={!data.configured}>Weiter</button>
	</form>
</main>

<style>
	main {
		min-height: 100dvh;
		display: grid;
		place-items: center;
		padding: 1.5rem;
	}
	form {
		width: min(100%, 24rem);
		display: grid;
		gap: 0.75rem;
	}
	.kicker {
		margin: 0;
		font-size: 0.8rem;
		text-transform: uppercase;
		letter-spacing: 0.12em;
		color: var(--muted);
	}
	h1 {
		margin: 0;
		font-size: clamp(1.8rem, 6vw, 2.4rem);
	}
	p {
		margin: 0 0 0.4rem;
	}
	.field span {
		color: var(--muted);
		font-size: 0.875rem;
	}
	.btn {
		margin-top: 0.5rem;
		padding: 0.8rem;
	}
	code {
		font-size: 0.85em;
		background: var(--surface);
		padding: 0.1rem 0.3rem;
		border-radius: 6px;
	}
</style>
