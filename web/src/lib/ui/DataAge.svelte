<script lang="ts">
	import type { Freshness } from '#lib/server/overview/views.js';

	let { of }: { of: Freshness } = $props();
</script>

{#if of.state === 'ok'}
	<p class="muted small">Measured {of.age}</p>
{:else if of.state === 'old'}
	<p class="notice">
		<strong>This data is old.</strong>
		{of.label}: measured {of.age}{of.time && `, ${of.time}`}. Run <code>web/push-snapshots</code> on the
		Mac.
	</p>
{:else if of.state === 'missing'}
	<p class="notice">
		<strong>No data yet.</strong>
		{of.label}: run <code>web/push-snapshots</code> on the Mac to send it.
	</p>
{:else}
	<p class="notice">
		<strong>The app cannot read this data.</strong>
		{of.label}: the file has another version than this release. Run <code>web/push-snapshots</code> on the
		Mac.
	</p>
{/if}
