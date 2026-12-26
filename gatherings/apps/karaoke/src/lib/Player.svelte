<script lang="ts">
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import type { Deck } from '#lib/decks.js';

	let { deck, slides, minutes = 5 }: { deck: Deck; slides: string[]; minutes?: number } = $props();

	const total = $derived(slides.length);

	let index = $state(0);
	let overview = $state(false);
	let help = $state(false);
	let chrome = $state(true);
	/**
	 * Seconds left on the clock, negative once it is over. `null` until the component mounts, so
	 * this file still renders on the server without touching a browser clock.
	 */
	let left = $state<number | null>(null);
	let running = $state(false);

	let stage: HTMLElement;
	let hideTimer: ReturnType<typeof setTimeout> | undefined;
	let endsAt = 0;

	const clamp = (n: number) => Math.max(0, Math.min(total - 1, n));

	function go(n: number) {
		index = clamp(n);
		overview = false;
		// Keep the position in the URL, so a reload or a shared link resumes on the same slide.
		history.replaceState(null, '', `#${index + 1}`);
		poke();
	}

	function poke() {
		chrome = true;
		clearTimeout(hideTimer);
		hideTimer = setTimeout(() => {
			if (!overview && !help) chrome = false;
		}, 2600);
	}

	function toggleFullscreen() {
		if (document.fullscreenElement) document.exitFullscreen();
		else stage?.requestFullscreen?.().catch(() => {});
	}

	function startTimer() {
		const from = left && left > 0 ? left : minutes * 60;
		endsAt = performance.now() + from * 1000;
		left = from;
		running = true;
	}

	function pauseTimer() {
		if (!running) return;
		left = Math.max(0, (endsAt - performance.now()) / 1000);
		running = false;
	}

	function resetTimer() {
		running = false;
		left = minutes * 60;
	}

	onMount(() => {
		left = minutes * 60;
		const fromHash = Number(location.hash.replace('#', ''));
		if (Number.isInteger(fromHash) && fromHash >= 1 && fromHash <= total) index = fromHash - 1;

		// The next slide is on screen in a second; fetch it now so a slow projector still looks instant.
		const preload = (n: number) => {
			if (slides[n]) new Image().src = slides[n];
		};

		function onKey(e: KeyboardEvent) {
			const k = e.key;
			if (k === 'ArrowRight' || k === 'ArrowDown' || k === ' ' || k === 'PageDown' || k === 'l') {
				e.preventDefault();
				go(index + 1);
			} else if (k === 'ArrowLeft' || k === 'ArrowUp' || k === 'PageUp' || k === 'j') {
				e.preventDefault();
				go(index - 1);
			} else if (k === 'Home') {
				go(0);
			} else if (k === 'End') {
				go(total - 1);
			} else if (k === 'f') {
				toggleFullscreen();
			} else if (k === 't') {
				running ? pauseTimer() : startTimer();
			} else if (k === 'r') {
				resetTimer();
			} else if (k === 'o') {
				overview = !overview;
				chrome = true;
			} else if (k === '?') {
				help = !help;
				chrome = true;
			} else if (k === 'Escape') {
				if (help) help = false;
				else if (overview) overview = false;
				else goto(`/d/${deck.slug}`);
			} else return;
			preload(index + 1);
		}

		window.addEventListener('keydown', onKey);
		window.addEventListener('mousemove', poke);
		window.addEventListener('touchstart', poke, { passive: true });
		poke();

		const tick = setInterval(() => {
			if (!running) return;
			left = (endsAt - performance.now()) / 1000;
		}, 200);

		return () => {
			window.removeEventListener('keydown', onKey);
			window.removeEventListener('mousemove', poke);
			window.removeEventListener('touchstart', poke);
			clearInterval(tick);
			clearTimeout(hideTimer);
		};
	});

	const shown = $derived(left ?? minutes * 60);
	const clock = $derived.by(() => {
		const s = Math.abs(Math.ceil(shown));
		const text = `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
		return { text, over: shown < 0, soon: shown >= 0 && shown <= 30 };
	});
</script>

<svelte:head>
	<title>{deck.title} · Karaoke</title>
</svelte:head>

<div
	bind:this={stage}
	class="stage"
	class:dim={!chrome && !overview && !help}
	role="region"
	aria-label="Folie {index + 1} von {total}: {deck.title}"
>
	<img src={slides[index]} alt="Folie {index + 1} von {total}" decoding="async" />

	<!-- Tap zones for phones: the middle of a slide stays neutral so a stray tap does not skip. -->
	<button class="zone prev" onclick={() => go(index - 1)} aria-label="Vorherige Folie"></button>
	<button class="zone next" onclick={() => go(index + 1)} aria-label="Nächste Folie"></button>

	<div class="timer" class:over={clock.over} class:soon={clock.soon} class:live={running}>
		{#if clock.over}−{/if}{clock.text}
	</div>

	<div class="bar" class:hidden={!chrome && !overview && !help}>
		<div class="left">
			<button onclick={() => go(index - 1)} disabled={index === 0} aria-label="Zurück">←</button>
			<span class="count"><b>{index + 1}</b>/{total}</span>
			<button onclick={() => go(index + 1)} disabled={index === total - 1} aria-label="Weiter">→</button>
		</div>
		<div class="mid">
			<span class="title">{deck.title}</span>
		</div>
		<div class="right">
			<button onclick={() => (running ? pauseTimer() : startTimer())} aria-label="Timer">
				{ running ? '❙❙' : '▶' }
			</button>
			<button onclick={resetTimer} aria-label="Timer zurücksetzen">↺</button>
			<button onclick={() => (overview = !overview)} aria-pressed={overview} aria-label="Übersicht">▦</button>
			<button onclick={toggleFullscreen} aria-label="Vollbild">⛶</button>
			<a href="/d/{deck.slug}" aria-label="Verlassen">✕</a>
		</div>
	</div>

	<div class="progress" aria-hidden="true">
		<i style="width: {((index + 1) / total) * 100}%"></i>
	</div>

	{#if overview}
		<div class="overview" role="dialog" aria-label="Alle Folien">
			<ol>
				{#each slides as src, i (src)}
					<li>
						<button onclick={() => go(i)} aria-current={i === index}>
							<img {src} alt="Folie {i + 1}" loading="lazy" decoding="async" />
							<span>{i + 1}</span>
						</button>
					</li>
				{/each}
			</ol>
		</div>
	{/if}

	{#if help}
		<div class="help" role="dialog" aria-label="Tastenkürzel">
			<h2>Tasten</h2>
			<dl>
				<div><dt>→ / Leertaste</dt><dd>nächste Folie</dd></div>
				<div><dt>←</dt><dd>vorherige Folie</dd></div>
				<div><dt>F</dt><dd>Vollbild</dd></div>
				<div><dt>T</dt><dd>Timer starten oder pausieren</dd></div>
				<div><dt>R</dt><dd>Timer zurücksetzen</dd></div>
				<div><dt>O</dt><dd>Übersicht</dd></div>
				<div><dt>?</dt><dd>diese Hilfe</dd></div>
				<div><dt>Esc</dt><dd>zurück zum Deck</dd></div>
			</dl>
			<button class="btn quiet small" onclick={() => (help = false)}>Schließen</button>
		</div>
	{/if}

	<p class="rotate">Für volle Breite das Gerät quer halten</p>

	{#if !help && !overview}
		<button class="hint" class:hidden={chrome} onclick={() => (help = true)} aria-label="Tastenkürzel">?</button>
	{/if}
</div>

<style>
	.stage {
		position: fixed;
		inset: 0;
		display: grid;
		place-items: center;
		background: #000;
		overflow: hidden;
		touch-action: pan-y;
	}
	.stage > img {
		width: 100%;
		height: 100%;
		object-fit: contain;
		user-select: none;
		-webkit-user-drag: none;
	}
	.stage.dim {
		cursor: none;
	}
	.zone {
		position: absolute;
		top: 0;
		bottom: 0;
		width: 22%;
		border: 0;
		background: none;
		cursor: pointer;
		opacity: 0;
	}
	.zone.prev {
		left: 0;
	}
	.zone.next {
		right: 0;
	}
	.timer {
		position: absolute;
		top: max(0.75rem, env(safe-area-inset-top));
		right: max(0.9rem, env(safe-area-inset-right));
		padding: 0.15rem 0.7rem;
		border-radius: 999px;
		background: color-mix(in oklab, #000 55%, transparent);
		color: #fff;
		font: 600 1.05rem/1.6 ui-monospace, SFMono-Regular, Menlo, monospace;
		font-variant-numeric: tabular-nums;
		opacity: 0.55;
		transition:
			opacity 0.2s,
			background 0.2s,
			color 0.2s;
	}
	.timer.live,
	.timer.soon,
	.timer.over {
		opacity: 1;
	}
	.timer.soon {
		background: #b45309;
	}
	.timer.over {
		background: #b91c1c;
	}
	.bar {
		position: absolute;
		left: 50%;
		bottom: max(1rem, env(safe-area-inset-bottom));
		transform: translateX(-50%);
		display: flex;
		align-items: center;
		gap: 0.75rem;
		max-width: calc(100% - 2rem);
		padding: 0.4rem 0.5rem;
		border-radius: 999px;
		background: color-mix(in oklab, #101617 82%, transparent);
		border: 1px solid rgb(255 255 255 / 0.12);
		backdrop-filter: blur(12px);
		color: #eef4f4;
		transition:
			opacity 0.25s,
			transform 0.25s;
	}
	.bar.hidden {
		opacity: 0;
		transform: translateX(-50%) translateY(0.5rem);
		pointer-events: none;
	}
	.bar button,
	.bar a {
		display: grid;
		place-items: center;
		min-width: 2.5rem;
		height: 2.5rem;
		padding: 0 0.45rem;
		border: 0;
		border-radius: 999px;
		background: none;
		color: inherit;
		font: inherit;
		text-decoration: none;
		cursor: pointer;
		opacity: 0.8;
	}
	.bar button:hover,
	.bar a:hover {
		opacity: 1;
		background: rgb(255 255 255 / 0.1);
	}
	.bar button:disabled {
		opacity: 0.25;
		cursor: default;
	}
	.left,
	.right {
		display: flex;
		align-items: center;
		gap: 0.1rem;
	}
	.count {
		padding: 0 0.35rem;
		font-size: 0.85rem;
		font-variant-numeric: tabular-nums;
		opacity: 0.75;
	}
	.count b {
		opacity: 1;
		font-weight: 650;
	}
	.mid {
		flex: 1;
		min-width: 0;
	}
	@media (max-width: 40rem) {
		.mid {
			display: none;
		}
	}
	.title {
		display: block;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		font-size: 0.82rem;
		opacity: 0.6;
	}
	.progress {
		position: absolute;
		left: 0;
		bottom: 0;
		width: 100%;
		height: 2px;
		background: rgb(255 255 255 / 0.12);
	}
	.progress i {
		display: block;
		height: 100%;
		background: var(--accent);
		transition: width 0.2s;
	}
	.overview {
		position: absolute;
		inset: 0;
		overflow: auto;
		padding: clamp(1rem, 3vw, 2.5rem);
		background: color-mix(in oklab, #000 88%, transparent);
		backdrop-filter: blur(6px);
	}
	.overview ol {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(min(100%, 13rem), 1fr));
		gap: 0.7rem;
		margin: 0;
		padding: 0;
		list-style: none;
	}
	.overview button {
		position: relative;
		width: 100%;
		padding: 0;
		border: 1px solid rgb(255 255 255 / 0.15);
		border-radius: 10px;
		overflow: hidden;
		background: #000;
		cursor: pointer;
	}
	.overview button[aria-current='true'] {
		border-color: var(--accent);
		box-shadow: 0 0 0 2px var(--accent);
	}
	.overview img {
		display: block;
		width: 100%;
		height: auto;
	}
	.overview span {
		position: absolute;
		left: 0.35rem;
		bottom: 0.35rem;
		padding: 0 0.35rem;
		border-radius: 999px;
		background: rgb(0 0 0 / 0.65);
		color: #fff;
		font-size: 0.72rem;
	}
	.help {
		position: absolute;
		top: 50%;
		left: 50%;
		transform: translate(-50%, -50%);
		width: min(90vw, 26rem);
		padding: 1.25rem 1.4rem;
		border-radius: var(--radius);
		background: #101617;
		border: 1px solid rgb(255 255 255 / 0.14);
		color: #eef4f4;
	}
	.help h2 {
		margin: 0 0 0.8rem;
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.1em;
		opacity: 0.6;
	}
	.help dl {
		display: grid;
		gap: 0.35rem;
		margin: 0 0 1rem;
	}
	.help dl div {
		display: flex;
		justify-content: space-between;
		gap: 1rem;
		font-size: 0.9rem;
	}
	.help dt {
		font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
		opacity: 0.9;
	}
	.help dd {
		margin: 0;
		opacity: 0.65;
		text-align: right;
	}
	.rotate {
		/* Only a portrait phone needs this; a projector is never in portrait. */
		display: none;
		position: absolute;
		top: max(0.75rem, env(safe-area-inset-top));
		left: 50%;
		transform: translateX(-50%);
		margin: 0;
		padding: 0.2rem 0.7rem;
		border-radius: 999px;
		background: rgb(0 0 0 / 0.5);
		color: #fff;
		font-size: 0.72rem;
		opacity: 0.6;
		white-space: nowrap;
		pointer-events: none;
	}
	@media (orientation: portrait) and (max-width: 640px) {
		.rotate {
			display: block;
		}
	}
	.hint {
		position: absolute;
		left: max(0.9rem, env(safe-area-inset-left));
		bottom: max(1.1rem, env(safe-area-inset-bottom));
		width: 2.5rem;
		height: 2.5rem;
		border: 1px solid rgb(255 255 255 / 0.25);
		border-radius: 50%;
		background: rgb(0 0 0 / 0.55);
		color: #fff;
		font-size: 0.95rem;
		cursor: pointer;
		opacity: 0.72;
		transition: opacity 0.2s;
	}
	.hint:hover {
		opacity: 1;
	}
	.hint.hidden {
		opacity: 0;
		pointer-events: none;
	}
</style>
