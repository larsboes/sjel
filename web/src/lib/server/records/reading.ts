import type { Database } from 'bun:sqlite';
import { readingLink, type ReadingLink } from '#lib/reading.js';
import { isDate } from '#lib/trips/time.js';
import { RequestError } from '../body.js';
import { readAllShared, type SharedRecord } from './store.js';

type Capture = {
	id: string;
	name: string;
	url: string;
	reason: string;
	source: string;
	saved_at: string;
	feed_id?: string;
	entry_id?: string;
	commit_url?: string;
};
type ReadingFields = ReadingLink & {
	reason: string;
	source: string;
	saved_at: string;
	status: 'unread' | 'kept' | 'dismissed';
	captures: Capture[];
};
export type Reading = SharedRecord & { fields: ReadingFields };

export function readingRows(db: Database): Reading[] {
	return readAllShared(db, 'reading') as Reading[];
}

/** One source per save. A feed's own ID also survives a second download on another device. */
export function readingCapture(name: string, id: string, values: Record<string, unknown>, now: string) {
	const { source = 'Shell', saved_at: day, feed_id, entry_id, commit_url, ...editable } = values;
	const link = typeof editable.url === 'string' && readingLink(editable.url);
	if (!link) throw new RequestError(422, 'Give a public web link without credentials or access tokens.');
	if (typeof source !== 'string' || !['Mac', 'iPhone', 'Web', 'Feed', 'Shell', 'Bookmarks'].includes(source))
		throw new RequestError(422, 'Choose a known source for this link.');
	// An import keeps the day on which I saved the link.
	if (day !== undefined && (typeof day !== 'string' || !isDate(day) || day > now.slice(0, 10))) throw new RequestError(422, 'The day of the save must be a date that is not in the future.');
	const saved_at = day ? `${day}T00:00:00.000Z` : now;
	const item: Capture = { id, name, url: link.url, reason: '', source, saved_at };
	if (source === 'Feed') {
		if (typeof feed_id !== 'string' || !feed_id.trim() || feed_id.length > 2000 || typeof entry_id !== 'string' || !entry_id.trim() || entry_id.length > 2000)
			throw new RequestError(422, 'A feed entry needs its feed ID and entry ID.');
		item.feed_id = feed_id.trim();
		item.entry_id = entry_id.trim();
		if (commit_url !== undefined) {
			if (link.kind !== 'tool' || typeof commit_url !== 'string' || !/^https:\/\/github\.com\/[a-z0-9-]{1,39}\/[\w.-]{1,100}\/commit\/[a-f0-9]{40}$/i.test(commit_url))
				throw new RequestError(422, 'Provide a GitHub commit link for a project.');
			item.commit_url = commit_url;
		}
	} else if (feed_id !== undefined || entry_id !== undefined || commit_url !== undefined) throw new RequestError(422, 'Only feed entries take source details.');
	return { link, item, editable };
}

/** A reused capture ID can never claim a second link. Check inside the same transaction as the insert. */
export function readingTaken(db: Database, captures: Capture[], except = ''): boolean {
	return !!db.query(`select 1 from reading r, json_each(r.fields, '$.captures') c, json_each(?) incoming
		where r.id <> ? and (c.value ->> 'id' = incoming.value ->> 'id'
			or (c.value ->> 'feed_id' = incoming.value ->> 'feed_id' and c.value ->> 'entry_id' = incoming.value ->> 'entry_id'))
		limit 1`).get(JSON.stringify(captures), except);
}

/** A repeat appends provenance only. Changes to the title, reason and state need an explicit revision. */
export function appendCapture(before: ReadingFields, item: Capture): ReadingFields | null {
	const prior = before.captures.find((c) => c.id === item.id);
	if (prior) {
		if (item.feed_id && prior.feed_id === item.feed_id && prior.entry_id === item.entry_id) return null;
		if (prior.url !== item.url || prior.name !== item.name || prior.reason !== item.reason || prior.source !== item.source
			|| prior.feed_id !== item.feed_id || prior.entry_id !== item.entry_id)
			throw new RequestError(409, 'This capture ID is already in use.');
		return null;
	}
	if (item.feed_id && before.captures.some((c) => c.feed_id === item.feed_id && c.entry_id === item.entry_id)) return null;
	return { ...before, source: item.source, captures: [...before.captures, item] };
}
