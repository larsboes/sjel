export const connections = [
	{ from: 'trip', to: 'person', relation: 'companion', label: 'Travelled with' },
	{ from: 'person', to: 'place', relation: 'meeting', label: 'Met here' },
	{ from: 'person', to: 'person', relation: 'introduced', label: 'Introduced by' },
	{ from: 'film', to: 'trip', relation: 'film', label: 'Film of trip' },
	{ from: 'film', to: 'place', relation: 'film', label: 'Filmed here' },
	{ from: 'trip', to: 'place', relation: 'savedPlace', label: 'Saved for trip' },
	{ from: 'trip', to: 'place', relation: 'visit', label: 'Visited' },
	{ from: 'room', to: 'scan', relation: 'scan', label: 'Room in scan' }
];
export const other = (edge: { from: string; to: string }, id: string) => (edge.from === id ? edge.to : edge.from);
