import { getApp } from '#lib/server/app.js';
import { bookingTrips } from '#lib/server/trips/service.js';
import type { RequestHandler } from './$types.js';

/** The trips that a booking from a mail can go into. `add_booking` in `POST /api/trips/<id>/changes` adds it. */
export const GET: RequestHandler = () => Response.json({ trips: bookingTrips(getApp().db) });
