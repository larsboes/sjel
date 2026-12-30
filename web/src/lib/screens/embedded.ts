/** One page of this app as a screen of the Swift apps. README.md#single-web-screens */

/** The apps add it to their user agent: `SjelWebModel.agent` in `sjel-kit/Sources/SjelKit/SjelWebScreen.swift`. */
export const SCREEN_AGENT = 'SjelScreen/';

/** An app that was installed before the split has no such name and keeps the menu. */
export const isScreen = (userAgent: string | null) => userAgent?.includes(SCREEN_AGENT) ?? false;
