# People contacts

Transfers imported phone numbers, email addresses and birthdays from [Sjel records](../web/README.md#records) to Google Contacts.
Run these commands yourself on the Mac. Never give an agent access to the records or the export.
The address comes from `~/.config/sjel/web-url`. The tool does not read or write vault notes.

```sh
python3 people_contacts.py export          # writes ~/.local/state/sjel/people-contacts/people.vcf
python3 people_contacts.py strip           # dry run: count records selected for cleanup
python3 people_contacts.py strip --confirm # only after checking every transfer in Contacts
```

Google Contacts already holds most people, so the import must not create duplicates.
`match.swift` merges through Apple Contacts, which shows the Google account's contacts and
writes edits back to Google:

```sh
swift match.swift          # dry run: counts and plan.json, nothing written
swift match.swift --apply  # add missing phones, emails and birthdays; create unmatched people
```

It matches by phone, then email, then full name. A matched contact only gains what it lacks.
Several contacts with the same name, or a different birthday, go to `review` and stay untouched.
New contacts go to the default container: set it to the Google account first (Contacts >
Settings > General > Default account). Resolve every skipped or review entry before confirming cleanup. The tool cannot verify a Contacts import.
Do not export again between import and cleanup. Another export replaces the comparison file.
If that happens, repeat the import and verification before confirming removal.
`strip` requires the same Sjel ID, name and exported value. The server checks every revision and rejects the whole batch on a conflict.
Run the preview again after a conflict. Use the returned batch with the [undo API](../web/README.md#records) to reverse a cleanup.

`exported.json` retains the name suffix expected by `match.swift`. No corresponding note is needed.
A pre-migration manifest cannot authorize cleanup.

The export holds personal data. It stays in `~/.local/state/`, outside iCloud and the vault,
with mode 600. Delete it after the import.
