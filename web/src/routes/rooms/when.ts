/** `2026-01-31_1830` as `31 Jan 2026, 18:30`. The stamp has no time zone, so it is shown as it is. */
export function when(stamp: string): string {
	const [day, time] = stamp.split('_') as [string, string?];
	const date = new Date(`${day}T00:00:00Z`).toLocaleDateString('en-GB', {
		day: 'numeric',
		month: 'short',
		year: 'numeric',
		timeZone: 'UTC'
	});
	return time ? `${date}, ${time.slice(0, 2)}:${time.slice(2)}` : date;
}
