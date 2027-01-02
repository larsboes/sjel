import { expect, test } from 'bun:test';
import { projectOf, WITHOUT_NOTE, type Project } from '../overview/notes.js';
import type { OpenTask } from '../overview/tasks.js';
import { match } from './match.js';

const note = (id: string, more: Partial<Project> = {}): Project => ({ ...projectOf({ id, record: '', vault: '', status: 'active', priority: null, next: '', summary: '', body: '' }), ...more });
const record = (id: string, name: string, more: Partial<Project> = {}) => note(`${WITHOUT_NOTE}/${id}`, { name, hasNote: false, ...more });
/** Without a folder it is a task of the app, which names only its project. */
const task = (project: string, title: string, folder: string | null = null): OpenTask => ({ path: `${project}/${title}`, title, project, folder, href: `/tasks/${title}`, priority: 3, due: null, doing: false, repeat: null, record: null });
const joined = (projects: Project[], names: string[], groups: Record<string, string> = {}) => match(projects, { names, groups });
const CLIENT = 'Client work';
const groups = { 'Bakery/': CLIENT, 'Mill/': 'Clients' };

test('a project has the one repository with its name, and the other way round', () => {
	const [kit, path] = [record('1', 'Data Kit'), record('2', 'own/app')];
	const { repositoriesOf, projectOf } = joined([kit, path], ['own/data-kit', 'own/app', 'collab/app']);
	expect(repositoriesOf(kit)).toEqual(['own/data-kit']);
	expect(projectOf('own/data-kit')).toBe(kit);
	// The whole path is certain, although the name is not.
	expect(repositoriesOf(path)).toEqual(['own/app']);
	expect(projectOf('collab/app')).toBeNull();
});

test('a record can have the name of its note or its own', () => {
	const project = note('Work/Garden/Garden', { name: 'Vegetables' });
	expect(joined([project], ['own/garden']).repositoriesOf(project)).toEqual(['own/garden']);
	expect(joined([project], ['own/garden', 'own/vegetables']).repositoriesOf(project)).toEqual([]);
});

test('a folder of repositories with the name of a project belongs to it, and one inside can have its own project', () => {
	const [whole, web, own] = [note('Work/Garden/Garden'), note('Work/Garden/Web'), record('1', 'Own')];
	const { repositoriesOf, projectOf } = joined([whole, web, own], ['garden', 'garden/web', 'garden/api', 'gardener', 'own/pond']);
	expect(repositoriesOf(whole)).toEqual(['garden', 'garden/api', 'garden/web']);
	expect(projectOf('garden/web')).toBe(web);
	expect(projectOf('garden/api')).toBe(whole);
	expect(projectOf('gardener')).toBeNull();
	// `own` only sorts projects.
	expect(repositoriesOf(own)).toEqual([]);
});

test('nothing matches when the name is not there or could mean two', () => {
	const [app, boat, sign] = [record('1', 'App'), record('2', 'Boat'), record('3', '!')];
	const { repositoriesOf, projectOf } = joined([app, boat, sign], ['own/app', 'collab/app', 'own/?']);
	expect([app, boat, sign].map(repositoriesOf)).toEqual([[], [], []]);
	expect(projectOf('own/app')).toBeNull();
});

test('two open projects with one name get nothing, and a closed one steps back', () => {
	const [first, second, closed] = [record('1', 'Boat'), record('2', 'boat'), record('3', 'Boat', { closed: true })];
	expect(joined([first, second], ['own/boat']).projectOf('own/boat')).toBeNull();
	const { repositoriesOf, projectOf } = joined([closed, first], ['own/boat']);
	expect(projectOf('own/boat')).toBe(first);
	expect(repositoriesOf(closed)).toEqual([]);
	expect(joined([closed], ['own/boat']).repositoriesOf(closed)).toEqual(['own/boat']);
});

test('the folder of a note chooses between two repositories, and never leads to another client', () => {
	const [bakery, mill, loose] = [note('Work/Bakery/Site'), note('Work/Mill/Site'), record('1', 'Site')];
	const names = ['Bakery/apps/site', 'Mill/apps/site', 'own/site'];
	const { repositoriesOf } = joined([bakery, mill, loose], names, groups);
	expect([bakery, mill, loose].map(repositoriesOf)).toEqual([['Bakery/apps/site'], ['Mill/apps/site'], []]);
	expect(joined([mill], ['Bakery/apps/site', 'Mill/api'], groups).repositoriesOf(mill)).toEqual([]);
});

test('the first folder is the client, also below the folder for all clients', () => {
	const { clients } = joined([], ['Bakery/apps/site', 'Bakery/apps/shop', 'Mill/api', 'clients/pond', 'own/site', 'lone'], { ...groups, lone: CLIENT });
	expect(clients).toEqual(['Bakery', 'lone', 'Mill', 'pond']);
	expect(joined([], ['own/site']).clients).toEqual([]);
	expect(joined([], ['own/site']).client('own', [])).toBeNull();
});

test('a client has its projects, the repositories without one, and the tasks of all', () => {
	const main = note('Work/Bakery/Bakery');
	const site = note('Work/Bakery/Site');
	/** It has no repository, and stands with the others in the notes. */
	const poster = note('Work/Bakery/Poster');
	const closed = note('Work/Bakery/Old', { closed: true });
	const other = note('Work/Mill/Poster');
	const garden = record('1', 'Garden');
	const { client, clientOfProject } = joined([main, site, poster, closed, other, garden], ['Bakery/apps/site', 'Bakery/apps/shop', 'Mill/api', 'own/garden'], groups);
	const tasks = [
		task('Bakery', 'Call', 'Work/Bakery'), task('Site', 'Header'), task('shop', 'Prices'), task('Old', 'Forgotten'),
		// Two clients have a project with this name, so the task says nothing.
		task('Poster', 'Print'), task('Garden', 'Water'), task('', 'Alone')
	];
	const bakery = client('Bakery', tasks)!;
	expect(bakery.projects).toEqual([main, site, poster]);
	expect(bakery.repositories).toEqual(['Bakery/apps/shop', 'Bakery/apps/site']);
	expect(bakery.alone).toEqual(['Bakery/apps/shop']);
	expect(bakery.tasks.map(({ title }) => title).sort()).toEqual(['Call', 'Header', 'Prices']);
	expect(client('Mill', tasks)).toMatchObject({ projects: [other], alone: ['Mill/api'], tasks: [] });
	expect([main, poster, garden].map(clientOfProject)).toEqual(['Bakery', 'Bakery', null]);
});

test('a client that is one repository does not show it again beside its project', () => {
	const bakery = record('1', 'Bakery');
	expect(joined([bakery], ['clients/bakery']).client('bakery', [])).toMatchObject({ projects: [bakery], alone: [] });
});

test('projects in a folder with the name of a repository are parts of it, and a project can name another one', () => {
	const [sails, hull, crew] = [note('Boat/Sails'), note('Boat/Hull', { closed: true }), note('Boat/Crew', { repository: 'own/people' })];
	const [first, second, gone] = [record('1', 'First film', { repository: 'film' }), record('2', 'Second film', { repository: 'film' }), record('3', 'Lost', { repository: 'own/lost' })];
	const { partOf, projectsIn, repositoriesOf, clientOfProject } = joined([sails, hull, crew, first, second, gone], ['own/boat', 'own/people', 'film'], { film: CLIENT });
	expect([sails, crew, first, second, gone].map(partOf)).toEqual(['own/boat', null, 'film', 'film', null]);
	expect(projectsIn('own/boat')).toEqual([sails]);
	expect(projectsIn('film')).toEqual([first, second]);
	// It is the only one that names this repository, so the repository is its own.
	expect(repositoriesOf(crew)).toEqual(['own/people']);
	expect(projectsIn('own/people')).toEqual([crew]);
	expect(clientOfProject(first)).toBe('film');
	// The project with the name of the repository keeps it.
	const film = record('4', 'Film');
	const named = joined([film, first], ['film']);
	expect(named.projectsIn('film')).toEqual([film, first]);
	expect(named.repositoriesOf(film)).toEqual(['film']);
});
