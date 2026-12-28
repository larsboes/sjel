<script lang="ts">
	/** Where something is used. A place without a page, such as Homebrew, is plain text. */
	let { places, pages, limit = 3 }: { places: string[]; pages: Record<string, string>; limit?: number } = $props();
</script>

{#each places.slice(0, limit) as place, i (place)}{i ? ', ' : ''}{#if pages[place]}<a href={pages[place]}>{place}</a
		>{:else}{place}{/if}{/each}{#if places.length > limit}, +{places.length - limit} more{/if}
