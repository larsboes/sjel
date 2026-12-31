<script lang="ts">
	import Picture from '#lib/life/Picture.svelte';

	/** A group is known by the picture of its goal, or by its first letter. */
	let { name, picture }: { name: string; picture: string } = $props();
</script>

<div aria-hidden="true">{#if picture}<Picture id={picture} />{:else}{name.charAt(0)}{/if}</div>

<style>
	div {
		position: relative;
		display: grid;
		flex: none;
		place-items: center;
		align-self: start;
		width: 2.75rem;
		height: 2.75rem;
		border-radius: 0.875rem;
		background: var(--accent-soft);
		color: var(--accent);
		font-size: 1.125rem;
		font-weight: 640;
	}
</style>
