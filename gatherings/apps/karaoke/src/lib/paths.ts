/** Only same-site paths, so `?next=` cannot bounce a logged-in guest to another host. */
export function safeNext(next: string | null, fallback = '/'): string {
	if (!next || !next.startsWith('/') || next.startsWith('//')) return fallback;
	return next;
}
