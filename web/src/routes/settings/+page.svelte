<script lang="ts">
	import { refreshAll } from '$app/navigation';

	let { data } = $props();
	const uid = $props.id();
	let typed = $state('');
	let problem = $state('');
	let done = $state('');
	let busy = $state(false);
	let copied = $state(false);

	const APIS = [
		{ name: 'Maps JavaScript API', id: 'maps-backend.googleapis.com' },
		{ name: 'Places API (New)', id: 'places.googleapis.com' },
		{ name: 'Routes API', id: 'routes.googleapis.com' }
	];
	const day = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' });

	async function put(value: string | null, message: string) {
		busy = true;
		problem = done = '';
		try {
			const response = await fetch('/api/settings/map', {
				method: 'PUT',
				headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
				body: JSON.stringify({ value })
			});
			if (!response.ok) {
				problem = ((await response.json().catch(() => ({}))) as { error?: string }).error ?? 'The key was not saved.';
				return;
			}
			typed = '';
			done = message;
			await refreshAll();
		} catch {
			problem = 'No connection. Nothing changed.';
		} finally {
			busy = false;
		}
	}
	function save(event: SubmitEvent) {
		event.preventDefault();
		void put(typed, 'Saved. Open a trip and press the map button.');
	}
	async function copy() {
		await navigator.clipboard.writeText(data.origin);
		copied = true;
		setTimeout(() => (copied = false), 2000);
	}
</script>

<svelte:head><title>Settings · Sjel</title></svelte:head>

<div class="block"><h1>Settings</h1></div>

<section class="panel block">
	<h2>Google map</h2>
	<p>{data.saved ? `On. The key was saved on ${day(data.saved)}.` : 'Off. With a key from Google, each trip gets a live map with places and routes.'}</p>

	<form onsubmit={save}>
		<div class="field">
			<label for="{uid}-key">{data.saved ? 'New key' : 'Key'}</label>
			<input class="input" id="{uid}-key" bind:value={typed} type="password" autocomplete="off" autocapitalize="none" spellcheck="false" aria-invalid={problem ? 'true' : undefined} aria-describedby="{uid}-note" />
		</div>
		<p id="{uid}-note" class="small" role="status">{problem || done}</p>
		<div class="actions">
			<button class="button primary" disabled={busy}>{data.saved ? 'Replace' : 'Save'}</button>
			{#if data.saved}<button type="button" class="button danger" disabled={busy} onclick={() => put(null, 'Removed. The map is off.')}>Remove</button>{/if}
		</div>
	</form>

	<details open={!data.saved}>
		<summary>Get a key</summary>
		<ol>
			<li><a href="https://console.cloud.google.com/projectcreate" target="_blank" rel="noreferrer">Create a project</a> only for this map, such as “Sjel map”. <a href="https://console.cloud.google.com/projectselector/billing" target="_blank" rel="noreferrer">Connect a billing account</a>.</li>
			<li>
				In that project, turn on these three:
				<ul>
					{#each APIS as { name, id } (id)}<li><a href="https://console.cloud.google.com/apis/library/{id}" target="_blank" rel="noreferrer">{name}</a></li>{/each}
				</ul>
			</li>
			<li><a href="https://console.cloud.google.com/projectselector/google/maps-apis/credentials" target="_blank" rel="noreferrer">Create an API key</a>. Under <b>API restrictions</b>, choose only these three.</li>
			<li>
				Under <b>Application restrictions</b>, choose <b>Websites</b> and add this address:
				<span class="address"><code>{data.origin}</code><button type="button" class="button" onclick={copy}>{copied ? 'Copied' : 'Copy'}</button></span>
			</li>
			<li>Set low daily <a href="https://console.cloud.google.com/project/_/google/maps-apis/quotas" target="_blank" rel="noreferrer">quotas</a> where Google offers them. A budget only sends a warning. It does not stop costs.</li>
			<li>Copy the key into the field above.</li>
		</ol>
	</details>
</section>

<style>
	form {
		max-width: 32rem;
		margin-block: 1rem;
	}
	.actions {
		margin-block-start: 0.75rem;
	}
	ol {
		padding-inline-start: 1.5rem;
		list-style: decimal;
	}
	ul {
		padding-inline-start: 1.25rem;
		list-style: disc;
	}
	.actions,
	.address {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}
	summary {
		line-height: var(--target);
		cursor: pointer;
	}
	li {
		margin-block: 0.5rem;
	}
	code {
		overflow-wrap: anywhere;
	}
</style>
