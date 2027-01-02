/** What happens now, from the last snapshot `activity`. The projects and the atlas read it through here. */
import { glanceOf, type Glance, type Live } from '#lib/projects/live.js';
import type { SnapshotStore } from '../overview/snapshots.js';
import { freshness, type Freshness } from '../overview/views.js';
import type { Activity, Repository } from './schema.js';

export type Reading = {
	/** Null without a snapshot that this release can read. Check `age` before you call something in it current. */
	data: Activity | null;
	age: Freshness;
	/** The repositories of `paths` that the snapshot has. One without a commit for a month is not in it. */
	of(paths: readonly string[]): Repository[];
	/** The same in one line, without the titles of the sessions. */
	glance(paths: readonly string[]): Glance | null;
	/** What a page needs to say how old this is. */
	live: Live;
};

export function activityOf(snapshots: SnapshotStore, now = Date.now()): Reading {
	const loaded = snapshots.get('activity');
	const age = freshness('activity', loaded, now);
	const data = loaded.state === 'ok' ? loaded.data : null;
	const of = (paths: readonly string[]) => data?.repos.filter(({ path }) => paths.includes(path)) ?? [];
	return {
		data,
		age,
		of,
		glance: (paths) => glanceOf(of(paths), age.at),
		live: { state: age.state, at: age.at, problems: data?.problems ?? [] }
	};
}
