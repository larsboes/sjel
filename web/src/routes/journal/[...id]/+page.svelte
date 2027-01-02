<script lang="ts">
	import EditText from '#lib/note/EditText.svelte';

	let { data } = $props();
</script>

<svelte:head><title>{data.title} · Journal · Sjel</title></svelte:head>

<div class="block">
	<p class="small"><a href="/journal">Journal</a></p>
</div>

{#key data.text.note}<EditText title={data.title} summary={data.summary} page label="Journal text" to="/api/journal/text" {...data.text} blocks={data.blocks} />{/key}

{#if data.before || data.after}
	<nav aria-label="Adjacent journal notes">
		{#if data.before}<a class="button" href={data.before.href} rel="prev">{data.before.title}</a>{/if}
		{#if data.after}<a class="button next" href={data.after.href} rel="next">{data.after.title}</a>{/if}
	</nav>
{/if}
{#if data.obsidian}<p class="small"><a href={data.obsidian}>Open in Obsidian</a></p>{/if}

<style>
	nav {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}
	.next {
		margin-left: auto;
	}
</style>
