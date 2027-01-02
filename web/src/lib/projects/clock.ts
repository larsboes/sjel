import { createSubscriber } from 'svelte/reactivity';

const subscribe = createSubscriber((update) => {
	const timer = setInterval(update, 60_000);
	return () => clearInterval(timer);
});

/** The time for an age on the screen. What reads it is drawn again each minute. */
export const clock = {
	get now(): number {
		subscribe();
		return Date.now();
	}
};
