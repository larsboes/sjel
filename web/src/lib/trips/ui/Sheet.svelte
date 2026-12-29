<script lang="ts">
	import type { Snippet } from 'svelte';
	import Icon from './Icon.svelte';

	type Props = { title: string; onclose: () => void; children: Snippet; wide?: boolean };
	let { title, onclose, children, wide = false }: Props = $props();
	const id = $props.id();

	function open(dialog: HTMLDialogElement) {
		dialog.showModal();
		return () => dialog.close();
	}
	/** A click beside the sheet closes it. `closedby` does that only in some browsers. */
	function click(event: MouseEvent) {
		const dialog = event.currentTarget as HTMLDialogElement;
		if (event.target !== dialog) return;
		const box = dialog.getBoundingClientRect();
		const { clientX: x, clientY: y } = event;
		if (x < box.left || x > box.right || y < box.top || y > box.bottom) close(dialog);
	}
	/** A field saves when it loses the focus. */
	const settle = () => (document.activeElement as HTMLElement | null)?.blur();
	function close(dialog: HTMLDialogElement) {
		settle();
		dialog.close();
	}
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions (Escape and the button close it too) -->
<dialog class={['sheet', { broad: wide }]} aria-labelledby={id} {@attach open} onclick={click} oncancel={settle} {onclose}>
	<div class="head">
		<h2 {id} tabindex="-1">{title}</h2>
		<button type="button" class="button icon" aria-label="Close" onclick={(e) => close(e.currentTarget.closest('dialog')!)}>
			<Icon name="close" />
		</button>
	</div>
	<div class="body">{@render children()}</div>
</dialog>

<style>
	.head {
		position: sticky;
		z-index: 1;
		top: 0;
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 1rem;
		padding: 0.75rem 0.75rem 0.5rem 1.25rem;
		background: linear-gradient(var(--glass-strong) 70%, transparent);
	}
	h2 {
		min-width: 0;
	}
	h2:focus {
		outline: none;
	}
	.body {
		padding: 0 1.25rem calc(1.5rem + env(safe-area-inset-bottom));
	}
	@media (width >= 56rem) {
		.broad {
			width: min(56rem, 100vw - 1.5rem);
		}
	}
</style>
