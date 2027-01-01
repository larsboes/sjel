/** Topic-only invalidation events for connected clients. Never carries record contents or personal data. */
type ChangeEvent = {
	topic: 'records' | 'snapshot' | 'trips' | 'explore';
	name: string;
};

type Listener = (event: ChangeEvent) => void;
const listeners = new Set<Listener>();

export function subscribeEvents(listener: Listener): () => void {
	listeners.add(listener);
	return () => {
		listeners.delete(listener);
	};
}

export function notifyChange(topic: ChangeEvent['topic'], name: string): void {
	if (!listeners.size) return;
	const event: ChangeEvent = { topic, name };
	for (const listener of listeners) listener(event);
}
