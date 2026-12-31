/**
 * The PDF of a ticket stays in the vault, and the trip has only its path. Sjel opens it there, so the homelab needs no copy.
 * `sjel-kit/Sources/SjelKit/TicketLink.swift` has the same rule for the path.
 */
const FOLDER = 'Atlas/Events/Trips/';

const pathOf = (notes: string) => {
	const path = notes.trim();
	return path.startsWith(FOLDER) && /[^/]\.pdf$/i.test(path) && !path.split('/').some((part) => !part || part.startsWith('.')) ? path : '';
};

/** Where a source leads: its page, or its PDF in the vault. Empty when it has neither. */
export function sourceLink({ url, notes }: { url: string; notes: string }): string {
	if (url) return url;
	const path = pathOf(notes);
	return path && 'sjel://ticket?file=' + encodeURIComponent(path);
}
