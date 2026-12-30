/**
 * The homelab has no job queue any more. Installed apps from before its removal still ask here, and would show a missing
 * answer as a lost connection. An empty queue reads as "No open jobs". Delete this route when no such app is installed.
 */
export function GET() {
	const now = Date.now() / 1000;
	return Response.json(
		{ checkedAt: now, updatedAt: now, queue: { expiresAt: now + 30, nodes: [], jobs: [] } },
		{ headers: { 'cache-control': 'private, no-store' } }
	);
}
