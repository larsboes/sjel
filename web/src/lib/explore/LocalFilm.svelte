<script lang="ts">
	import { onDestroy } from 'svelte';
	let source = $state('');
	let failed = $state(false);
	function choose(file: File | undefined) {
		if (!file) return;
		if (source) URL.revokeObjectURL(source);
		source = URL.createObjectURL(file);
		failed = false;
	}
	onDestroy(() => {
		if (source) URL.revokeObjectURL(source);
	});
</script>

<div>
	<label>
		Play a local copy
		<input type="file" accept="video/*" onchange={(e) => choose(e.currentTarget.files?.[0])} />
	</label>
	{#if source && !failed}
		<!-- svelte-ignore a11y_media_has_caption (A private file chosen by its owner may have embedded captions.) -->
		<video controls playsinline src={source} onerror={() => (failed = true)}></video>
	{/if}
	<p class="muted small">
		{failed ? 'Cannot play this file here. Try a downloaded copy in a supported format.' : 'The video stays on this device.'}
	</p>
</div>

<style>
	div {
		background: var(--fill);
		padding: 0.8rem;
		border-radius: 1rem;
	}
	label {
		display: grid;
		gap: 0.45rem;
		font-weight: 600;
	}
	input,
	video {
		width: 100%;
		min-width: 0;
	}
	video {
		margin-top: 0.5rem;
		border-radius: 0.5rem;
	}
</style>
