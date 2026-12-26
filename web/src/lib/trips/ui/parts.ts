import type { OwnField, OwnKind } from '../custom.js';

/** What the other trips have, to use it again. Without an answer there is only nothing to offer. */
export async function otherParts(trip: string): Promise<{ kinds: OwnKind[]; fields: OwnField[] }> {
	try {
		const response = await fetch(`/api/trips/parts?except=${encodeURIComponent(trip)}`);
		if (response.ok) return await response.json();
	} catch {
		// The form for a new one works without it.
	}
	return { kinds: [], fields: [] };
}
/** Puts the cursor into the first field of a form that just opened. */
export const focusFirst = (form: HTMLElement) => form.querySelector<HTMLElement>('input, select')?.focus();
