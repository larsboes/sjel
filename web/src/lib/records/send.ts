/** Sends one change. The answer is the result or a sentence for the owner. */
export async function send<T>(method: 'PATCH' | 'POST' | 'PUT' | 'DELETE', path: string, body: unknown): Promise<{ done: T } | { problem: string; stale: boolean }> {
	try {
		const response = await fetch(path, {
			method,
			headers: { 'Content-Type': 'application/json', 'X-Sjel': '1' },
			body: JSON.stringify(body)
		});
		if (response.ok) return { done: (await response.json()) as T };
		const message = response.headers.get('content-type')?.startsWith('application/json')
			? ((await response.json()) as { error?: string })
			: {};
		return {
			problem: message.error ?? 'The change was not saved.',
			stale: response.status === 409
		};
	} catch {
		return { problem: 'No connection. The change was not saved.', stale: false };
	}
}
