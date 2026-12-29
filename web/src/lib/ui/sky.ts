export type Sky = 'night' | 'morning' | 'day' | 'evening';

/** The background for a local time such as 07:30. The colours are in app.css. */
export function skyAt(time: string): Sky {
	const hour = Number(time.slice(0, 2));
	if (hour < 5 || hour >= 22) return 'night';
	if (hour < 10) return 'morning';
	return hour < 17 ? 'day' : 'evening';
}
