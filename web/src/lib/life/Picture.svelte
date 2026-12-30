<script lang="ts">
	/** Fills the box around it. Without a picture it paints a calm field, so text on it stays readable. */
	let { id, large = false, alt = '' }: { id: string; large?: boolean; alt?: string } = $props();
</script>

{#if id}
	<img src="/api/life/pictures/{id}{large ? '' : '?size=small'}" {alt} loading="lazy" decoding="async" draggable="false" />
{:else}
	<span></span>
{/if}

<style>
	img,
	span {
		position: absolute;
		inset: 0;
		display: block;
		width: 100%;
		height: 100%;
		border-radius: inherit;
		object-fit: cover;
	}
	span {
		background: var(--deep-paint);
	}
</style>
