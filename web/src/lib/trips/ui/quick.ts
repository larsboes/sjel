import { isTime } from '../time.js';

/** Reads `10:30 Museum`, `9:00-11:15 Boat` and `Museum`. Only a time at the start counts, so no text is lost. */
export function parseQuick(text: string): { title: string; time: string | null; end_time: string | null } {
	const match = /^\s*(\d{1,2}[:.]\d{2})(?:\s*[-–]\s*(\d{1,2}[:.]\d{2}))?(?:\s+(.*))?$/.exec(text);
	const read = (value: string | undefined) => value?.replace('.', ':').padStart(5, '0') ?? null;
	const time = read(match?.[1]);
	const end_time = read(match?.[2]);
	if (!match || !isTime(time) || (end_time !== null && !isTime(end_time)))
		return { title: text.trim(), time: null, end_time: null };
	return { title: match[3]?.trim() ?? '', time, end_time };
}
