import type { Attachment } from 'svelte/attachments';

type Drop = { day: string; before: string | null | undefined };
type Options = {
	enabled: () => boolean;
	/** The open day. Its list shows where the item lands. */
	day: () => string;
	ondrop: (item: string, drop: Drop) => void;
};

const THRESHOLD = 5;
const EDGE = 88;

/**
 * Drags `[data-item]` rows inside `[data-items]`, and onto any `[data-day]`. A touch starts at the handle, so
 * the page still scrolls. A mouse can take the whole row. The arrow keys of the handle and the details of the
 * item do the same without a drag.
 */
export function dragItems({ enabled, day, ondrop }: Options): Attachment<HTMLElement> {
	return (root) => {
		let cancel: (() => void) | undefined;

		function down(event: PointerEvent) {
			if (cancel || !enabled() || event.button !== 0 || !event.isPrimary) return;
			const from = event.target as Element;
			const row = from.closest<HTMLElement>('[data-item]');
			const list = row?.closest<HTMLElement>('[data-items]');
			if (!row || !list) return;
			if (!from.closest('[data-handle]') && (event.pointerType !== 'mouse' || from.closest('input, select, a')))
				return;
			cancel = start(event, row, list);
		}

		function start(first: PointerEvent, row: HTMLElement, list: HTMLElement): () => void {
			const { pointerId } = first;
			const scrolled = scrollY;
			const listening = new AbortController();
			let { clientX: x, clientY: y } = first;
			let active = false;
			let drop: Drop | null = null;
			let target: HTMLElement | null = null;
			let frame = 0;

			function move(event: PointerEvent) {
				if (event.pointerId !== pointerId) return;
				({ clientX: x, clientY: y } = event);
				if (!active) {
					if (Math.hypot(x - first.clientX, y - first.clientY) < THRESHOLD) return;
					active = true;
					getSelection()?.removeAllRanges();
					root.classList.add('dragging');
					row.classList.add('dragged');
					frame = requestAnimationFrame(scroll);
				}
				follow();
			}
			function follow() {
				row.style.translate = `${x - first.clientX}px ${y - first.clientY + scrollY - scrolled}px`;
				aim();
			}
			function aim() {
				target?.classList.remove('target');
				row.classList.remove('lands');
				target = null;
				drop = null;
				list.classList.remove('drops');
				const over = [...root.querySelectorAll<HTMLElement>('[data-day]')].find((el) => {
					const box = el.getBoundingClientRect();
					return x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
				});
				if (over) {
					if (over.dataset.day === day()) return;
					target = over;
					over.classList.add('target');
					row.classList.add('lands');
					drop = { day: over.dataset.day!, before: undefined };
					return;
				}
				const area = list.getBoundingClientRect();
				if (x < area.left - 24 || x > area.right + 24 || y < area.top - 48 || y > area.bottom + 48) return;
				const rows = [...list.querySelectorAll<HTMLElement>('[data-item]')];
				const others = rows.filter((r) => r !== row);
				// The row keeps its slot while it moves, so the other rows stay where they are.
				const next = others.find((r) => {
					const box = r.getBoundingClientRect();
					return y < box.top + box.height / 2;
				});
				if (next === rows[rows.indexOf(row) + 1]) return;
				drop = { day: day(), before: next?.dataset.item ?? null };
				const line = next ? next.getBoundingClientRect().top : others.at(-1)!.getBoundingClientRect().bottom;
				list.style.setProperty('--drop', `${line - area.top}px`);
				list.classList.add('drops');
			}
			function scroll() {
				const by = y < EDGE ? y - EDGE : y > innerHeight - EDGE ? y - innerHeight + EDGE : 0;
				// The days of the phone are at the top edge, so a day under the finger stops the scrolling.
				if (by && !target) {
					scrollBy(0, by / 8);
					follow();
				}
				frame = requestAnimationFrame(scroll);
			}
			function end(keep: boolean) {
				cancelAnimationFrame(frame);
				listening.abort();
				cancel = undefined;
				if (!active) return;
				// The click after a drag would open the item.
				const swallow = (event: Event) => {
					event.stopPropagation();
					event.preventDefault();
				};
				document.addEventListener('click', swallow, { capture: true, once: true });
				setTimeout(() => document.removeEventListener('click', swallow, true));
				root.classList.remove('dragging');
				row.classList.remove('dragged', 'lands');
				row.style.translate = '';
				target?.classList.remove('target');
				list.classList.remove('drops');
				if (keep && drop) ondrop(row.dataset.item!, drop);
			}
			const options = { capture: true, signal: listening.signal };
			document.addEventListener('pointermove', move, options);
			document.addEventListener('pointerup', (e) => e.pointerId === pointerId && end(true), options);
			document.addEventListener('pointercancel', (e) => e.pointerId === pointerId && end(false), options);
			document.addEventListener(
				'keydown',
				(e) => {
					if (e.key !== 'Escape' || !active) return;
					e.preventDefault();
					end(false);
				},
				options
			);
			return () => end(false);
		}

		root.addEventListener('pointerdown', down);
		return () => {
			cancel?.();
			root.removeEventListener('pointerdown', down);
		};
	};
}
