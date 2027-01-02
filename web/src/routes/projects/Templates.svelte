<script lang="ts">
	import type { Workshop } from '#lib/server/projects/workshop.js';
	import { counted } from '#lib/ui/text.js';

	/** The templates that the repositories come from, and what is different now. */
	let { of, named }: { of: Workshop['templates']; /** With more than one repository, each row names its own. */ named: boolean } = $props();
</script>

<section class="block">
	<h2>Made from</h2>
	<ul class="rows" role="list">
		{#each of as one (one.repository + '\n' + one.name)}
			<li>
				<p><a class="name" href={one.href} data-sveltekit-reload>{one.name}</a>{#if named}<span class="muted small">{' · '}{one.repository}</span>{/if}</p>
				{#if one.summary}<p class="muted small">{one.summary}</p>{/if}
				{#if !one.known}
					<p class="muted small">The inventory has no tools to compare.</p>
				{:else if !one.added.length && !one.missing.length && !one.versions.length}
					<p class="muted small">Same tools</p>
				{:else}
					<details>
						<summary class="small">{[one.added.length && `${one.added.length} added`, one.missing.length && `${one.missing.length} missing`, one.versions.length && counted(one.versions.length, 'other version'), `${one.same} the same`].filter(Boolean).join(' · ')}</summary>
						<dl class="small">
							{#if one.added.length}<dt>Added in the project</dt><dd>{one.added.join(', ')}</dd>{/if}
							{#if one.missing.length}<dt>Only in the template</dt><dd>{one.missing.join(', ')}</dd>{/if}
							{#if one.versions.length}<dt>Other version than the template</dt>{#each one.versions as tool (tool.name)}<dd>{tool.name}: {tool.project} (template {tool.template})</dd>{/each}{/if}
						</dl>
					</details>
				{/if}
			</li>
		{/each}
	</ul>
</section>

<style>
	li {
		overflow-wrap: anywhere;
	}
	summary {
		width: fit-content;
		line-height: var(--target);
		cursor: pointer;
	}
	dt {
		color: var(--muted);
	}
	dd + dt {
		margin-top: 0.5rem;
	}
</style>
