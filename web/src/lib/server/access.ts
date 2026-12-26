/**
 * Who may use the app. Tailscale Serve replaces both headers of a client with its own, so they are only true on
 * the Unix socket behind Tailscale Serve.
 */
export const LOGIN_HEADER = 'Tailscale-User-Login';
/** The Tailscale address of the device. Other machines can be signed in with the same login, such as a server. */
export const DEVICE_HEADER = 'X-Forwarded-For';
/** A page of another site cannot add this header without a CORS permission, which the app never gives. */
export const WRITE_HEADER = 'X-Sjel';

const READS = new Set(['GET', 'HEAD', 'OPTIONS']);

export type Access = { login: string } | { refused: string };

/** The names of a list with commas, in lower case. For logins and for device addresses. */
export function parseNames(value: string | undefined): Set<string> {
	const names = (value ?? '').split(',').map((name) => name.trim().toLowerCase());
	return new Set(names.filter(Boolean));
}

export type Allowed = { admins: Set<string>; devices: Set<string> };

/** Refuses by default: an empty list lets nobody in. `devLogin` replaces both headers. */
export function checkAccess(
	request: Request,
	{ admins, devices }: Allowed,
	devLogin?: string
): Access {
	const login = (devLogin ?? request.headers.get(LOGIN_HEADER) ?? '').trim().toLowerCase();
	if (!login) return { refused: 'No Tailscale login.' };
	if (!admins.has(login)) return { refused: 'This login has no access.' };
	const device = (request.headers.get(DEVICE_HEADER) ?? '').trim().toLowerCase();
	if (devLogin === undefined && !devices.has(device))
		return { refused: 'This device has no access.' };
	if (!READS.has(request.method) && request.headers.get(WRITE_HEADER) !== '1')
		return { refused: `A write needs the header "${WRITE_HEADER}: 1".` };
	return { login };
}
