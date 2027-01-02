type Field = HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement;
/** Outside a form, each of these saves at once or only changes the view. */
const AT_ONCE = new Set(['checkbox', 'radio', 'range', 'select-one']);

/** What the owner typed or chose on the open page and may not have saved. New data must not come over it. */
export class Typed {
	#fields = new Map<Field, string>();

	note(target: EventTarget | null): void {
		const field = target as Field | null;
		if (!field || !('value' in field)) return;
		if (field.type === 'search' || (!field.form && AT_ONCE.has(field.type)) || field.closest('[role="search"], search')) return;
		this.#fields.set(field, field.value);
	}
	/** A field that left the page, or that the page emptied after a save, holds nothing of the owner any more. */
	get any(): boolean {
		for (const [field, value] of this.#fields) {
			if (field.isConnected && field.value === value) return true;
			this.#fields.delete(field);
		}
		return false;
	}
	clear(): void {
		this.#fields.clear();
	}
}
