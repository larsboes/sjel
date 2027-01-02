/** The areas of the app. The sidebar, the bar of the phone and the search show the same ones. */
export type Area = {
	href: string;
	label: string;
	icon: string;
	/** In the bar at the bottom of the phone, which has room for four and More. */
	phone?: boolean;
};
export type Group = { title: string; areas: Area[] };

const GROUPS: Group[] = [
	{
		title: 'Day',
		areas: [
			{ href: '/', label: 'Home', phone: true, icon: 'M4 11 12 4l8 7M6 9.5V20h12V9.5' },
			{ href: '/life', label: 'Life', phone: true, icon: 'M12 20 4.750 12.750a4.500 4.500 0 0 1 6.500-6.250L12 7.250l.750-.750a4.500 4.500 0 0 1 6.500 6.250Z' },
			{ href: '/journal', label: 'Journal', icon: 'M7 3.500h11.500v17H7a2 2 0 0 1-2-2v-13a2 2 0 0 1 2-2ZM8.500 3.500v17M11.500 8h4M11.500 11.500h4' },
			{ href: '/calendar', label: 'Calendar', icon: 'M4 5h16v15H4ZM4 10h16M8 3v4m8-4v4' },
			{ href: '/tasks', label: 'Tasks', icon: 'M4 5.500l1.500 1.500L8.500 4M4 12l1.500 1.500 3-3M4 18.500 5.500 20l3-3M12 6h8M12 12.500h8M12 19h8' },
			{ href: '/trips', label: 'Trips', phone: true, icon: 'M9 7V4.5h6V7M4 7h16v12.5H4ZM8.500 7v12.5M15.500 7v12.5' },
			{ href: '/events', label: 'Events', icon: 'M4 7.500h16v3a2 2 0 0 0 0 4v3H4v-3a2 2 0 0 0 0-4ZM14 7.500v2m0 2.500v1.500m0 2.500v1.500' },
			{ href: '/journeys', label: 'Trains', icon: 'M6 4h12v12H6ZM6 10.5h12M9 13.5h.01M15 13.5h.01M8.5 16 6 20M15.5 16l2.5 4' }
		]
	},
	{
		title: 'Records',
		areas: [
			{ href: '/gear', label: 'Gear', icon: 'M6.5 20V10a5.5 5.5 0 0 1 11 0v10ZM9.5 5V3.500h5V5M9.500 14h5v6h-5Z' },
			{ href: '/explore', label: 'Explore', icon: 'M12 2a10 10 0 1 0 0 20 10 10 0 1 0 0-20ZM16 8l-2 6-6 2 2-6Z' },
			{ href: '/places', label: 'Places', icon: 'M12 21s-7-6.200-7-11.500a7 7 0 0 1 14 0C19 14.800 12 21 12 21ZM12 12a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5Z' },
			{ href: '/people', label: 'People', icon: 'M9 11.500a3.500 3.500 0 1 0 0-7 3.500 3.500 0 0 0 0 7ZM2.500 19.500a6.500 6.500 0 0 1 13 0M16 4.900a3.500 3.500 0 0 1 0 6.200M18 14.200a6.500 6.500 0 0 1 3.500 5.300' },
			{ href: '/applications', label: 'Applications', icon: 'M6 3.500h8.500L19 8v12.500H6ZM14 3.500V8.500h5M9.500 15l2 2 3.500-4' },
			{ href: '/books', label: 'Books', icon: 'M5 4h4v16H5ZM9 4h4v16H9ZM14 5.200l3.800-1 3.700 15-3.800 1Z' },
			{ href: '/rooms', label: 'Rooms', icon: 'M4 4h16v16H4ZM12 4v6M12 14v6M4 13h4' },
			{ href: '/finance', label: 'Finance', icon: 'M4 7.5A2.5 2.5 0 0 1 6.5 5h11A2.5 2.5 0 0 1 20 7.5v9a2.5 2.5 0 0 1-2.5 2.5h-11A2.5 2.5 0 0 1 4 16.5ZM4 10.5h16M8 15h3' }
		]
	},
	{
		title: 'Workshop',
		areas: [
			{ href: '/projects', label: 'Projects', phone: true, icon: 'M3.5 6.5h6l2 2.5h9V19h-17Z' },
			{ href: '/studio', label: 'Studio', icon: 'M12 3.5 19.500 7.750v8.500L12 20.500l-7.500-4.250v-8.500ZM4.500 7.750 12 12l7.500-4.250M12 12v8.500' },
			{ href: '/security', label: 'Security', icon: 'M12 3.5 19 6v5.5c0 4.5-3 7.5-7 9-4-1.5-7-4.5-7-9V6Z' },
			{ href: '/tools', label: 'Tools', icon: 'm12 3.5 8.5 4.5-8.5 4.5L3.5 8ZM3.5 12l8.5 4.5 8.5-4.5M3.5 16l8.5 4.5 8.5-4.5' },
			{ href: '/reading', label: 'Reading', icon: 'M12 6Q7 3 2 5v14q5-2 10 1 5-3 10-1V5q-5-2-10 1v14' },
			{ href: '/atlas', label: 'Atlas', icon: 'M4 4.500h16M4 9.500h16M4 14.500h16M4 19.500h16M8 4.500v5M15 9.500v5M10 14.500v5' },
			{ href: '/mac', label: 'Mac', icon: 'M4 6a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2ZM9 20h6M12 16v4' },
			{ href: '/map', label: 'Map', icon: 'M6 8.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM18 14.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM8 20.500a2.500 2.500 0 1 0 0-5 2.500 2.500 0 0 0 0 5ZM8.250 7.250l7.500 3.500M6.250 8.500l1.250 7M10 16.500l6-3' }
		]
	}
];
export const SETTINGS: Area = { href: '/settings', label: 'Settings', icon: 'M4 8h9M17 8h3M4 16h3M11 16h9M15 6v4M9 14v4' };

/** Without a train service, nothing leads to the search for trains. The page still takes a train by hand. */
export const groupsWith = (trains: boolean): Group[] =>
	GROUPS.map(({ title, areas }) => ({ title, areas: areas.filter(({ href }) => trains || href !== '/journeys') }));
