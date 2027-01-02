<script lang="ts">
	import { clock } from '#lib/projects/clock.js';
	import { isCurrent, type Live } from '#lib/projects/live.js';
	import { formatAge } from '#lib/overview-time.js';
	import { someOf } from '#lib/ui/text.js';

	/** Says only what is wrong: old, missing or incomplete live data. */
	let { of }: { of: Live } = $props();
</script>

{#if of.state === 'missing'}
	<p class="muted small" data-full>No live activity yet. Run <code>web/push-activity</code> on the Mac.</p>
{:else if of.state === 'unreadable'}
	<p class="notice" data-full>The app cannot read the live activity. It has another version than this release.</p>
{:else if !isCurrent(of.at, clock.now)}
	<p class="muted small" data-full>Live activity from the Mac: {of.at === null ? 'at an unknown time' : formatAge(of.at, clock.now)}.</p>
{:else if of.problems.length}
	<p class="muted small" data-full>Live activity has a gap. {someOf(of.problems)}.</p>
{/if}
