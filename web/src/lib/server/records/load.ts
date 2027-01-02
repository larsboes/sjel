import type { Database } from 'bun:sqlite';
import { error } from '@sveltejs/kit';
import { getApp } from '../app.js';
import { recordContext } from '../explore/neighbors.js';
import { asText, webAddress } from '../gear/items.js';
import { canEdit } from './edit.js';
import { formOf, recordRows, storedFields, VIEWS, type FormField, type Listed, type View } from './pages.js';
import { readAllShared, readShared, type SharedRecord } from './store.js';

const NODE_KIND: Record<Listed, string> = { places: 'place', people: 'person', events: 'event', applications: 'application', books: 'book' };

/** A field that names another record offers the records by name. */
const withChoices = (db: Database, form: FormField[]) =>
	form.map((field) =>
		field.type === 'record' && field.of
			? { ...field, options: [{ value: '', label: 'None' }, ...readAllShared(db, field.of).map(({ id, name }) => ({ value: id, label: name }))] }
			: field
	);

const about = (kind: Listed) => ({ kind, title: VIEWS[kind].title, one: VIEWS[kind].one, many: VIEWS[kind].title.toLowerCase() });

/** The data of a list page. The page itself searches in it. */
export function loadList(kind: Listed) {
	const { db } = getApp();
	const view: View = VIEWS[kind];
	return {
		...about(kind),
		all: view.filter.all,
		recent: view.recent?.label ?? null,
		oldest: view.recent?.oldest ?? null,
		next: view.recent?.next ?? null,
		pick: view.pick?.label ?? null,
		rows: recordRows(db, kind),
		form: withChoices(db, formOf(kind)),
		editable: canEdit(db, kind)
	};
}

const itsPage = ({ fields }: SharedRecord) => {
	const href = webAddress(asText(fields.url));
	return href ? [{ href, label: 'Open the page' }] : [];
};

/** The data of the page of one record. `links` gives the buttons that lead out of it. */
export function loadRecord(kind: Listed, id: string, links: (record: SharedRecord) => { href: string; label: string }[] = itsPage) {
	const { db, snapshots } = getApp();
	const record = readShared(db, kind, id);
	if (!record) error(404, `This ${VIEWS[kind].one} does not exist.`);
	return {
		...about(kind),
		record,
		form: withChoices(db, formOf(kind, record.fields)),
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
