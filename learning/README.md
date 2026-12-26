# LearningKit

The iPhone and Mac apps and their widgets use this Swift package to parse learning cards
from vault notes, present cards, and sync favorites, mastery and review progress. Existing
vaults store that progress in `.smiverk-learning.json`. Keep that filename when updating
the app so devices can continue sharing progress.

Browsing changes the card position in the device’s local app-group cache. Favoriting, marking
mastery and recording a review queue explicit card changes. The app applies them to the
latest available vault snapshot and keeps pending changes locally if saving fails. Widgets
queue favorites in the same cache for the app’s next sync. A refresh with no pending changes
reads the existing vault file. Keep both apps current so both writers use this protocol.

Run `swift test --package-path learning` from the repository root.
