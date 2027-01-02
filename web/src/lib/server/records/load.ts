import { error } from '@sveltejs/kit';
import { getApp } from '../app.js';
import { recordContext } from '../explore/neighbors.js';
import { canEdit } from './edit.js';
import { formOf, recordRows, storedFields, VIEWS, type Listed } from './pages.js';
import { readShared, type SharedRecord } from './store.js';

const NODE_KIND: Record<Listed, string> = { places: 'place', people: 'person', events: 'event' };

const about = (kind: Listed) => ({ kind, title: VIEWS[kind].title, one: VIEWS[kind].one, many: VIEWS[kind].title.toLowerCase() });

/** The data of a list page. The page itself searches in it. */
export function loadList(kind: Listed) {
	const { db } = getApp();
	const view = VIEWS[kind];
	return {
		...about(kind),
		all: view.filter.all,
		recent: 'recent' in view ? view.recent.label : null,
		rows: recordRows(db, kind),
		form: formOf(kind),
		editable: canEdit(db, kind)
	};
}

/** The data of the page of one record. `links` gives the buttons that lead out of it. */
export function loadRecord(kind: Listed, id: string, links: (record: SharedRecord) => { href: string; label: string }[] = () => []) {
	const { db, snapshots } = getApp();
	const record = readShared(db, kind, id);
	if (!record) error(404, `This ${VIEWS[kind].one} does not exist.`);
	return {
		...about(kind),
		record,
		form: formOf(kind, record.fields),
		stored: storedFields(record.fields),
		links: links(record),
		editable: canEdit(db, kind),
		ontology: recordContext(db, snapshots, `${NODE_KIND[kind]}:${id}`, {
			recordKind: kind,
			recordId: id,
			includePeople: kind === 'people'
		})
	};
}
