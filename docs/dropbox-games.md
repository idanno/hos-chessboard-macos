# Dropbox games library

Open **Game library… → Dropbox…**, connect your Dropbox account, then choose
**Merge with Dropbox**. This build is configured for the **HOS Board Games**
Dropbox app, so you can connect without entering an app key. Use the same Dropbox
account on each Mac.
The first merge creates the cloud library; later merges add games in both
directions. Only saved library games are included. Use **Save current recording**
before merging to include ongoing play.

Exact canonical PGN duplicates are skipped. Games with different details or moves
are retained as separate versions. Original PGN imports, including comments and
variations, are preserved for export. Existing local game identities and original
import links stay intact. Merge never deletes a game. Editing a previously merged
game means both the old and edited versions may appear after the next merge.
Disconnecting removes this Mac's sign-in credentials and leaves the games intact.

## One-time Dropbox app registration

The app uses Dropbox's official API. **HOS Board Games** is already registered,
and its public app key is included in this build. The following steps are for
developers creating a separate Dropbox app; they are not needed to connect this
build. A developer registers an app once, and other Macs use that same public
app key.

1. Open the [Dropbox App Console](https://www.dropbox.com/developers/apps).
2. Create a scoped-access app with **App folder** access. Complete Dropbox's API
   agreement.
3. Under Permissions, enable `files.content.read` and `files.content.write`, then
   save the changes.
4. Under Settings → OAuth 2, register this exact redirect URI:
   `hosboard-dropbox://oauth/callback`.
5. Copy the **App key** into the app's Dropbox setup field. No app secret is needed.
6. Choose **Connect Dropbox…** and authorize access in the browser.

For builds distributed to other Macs, add the public app key as a string named
`DropboxAppKey` in `Resources/Info.plist` before `make app`. The key is a public
client identifier; do not put an app secret, access token, or refresh token in the
source or bundle. A successful connection also remembers the app key locally.

App folder access limits HOS Board to its own Dropbox folder. This release supports
multiple Macs using one Dropbox account; it does not implement a shared library
between different Dropbox accounts. Developer-mode account limits and production
approval are managed in the Dropbox console.

## Storage and failure handling

The cloud file is `/games-library-v1.json` inside the app folder, shown under
`Apps/<Dropbox app folder name>/` in Dropbox. It contains portable game records
and original imports. The live SQLite database and current-game autosave are
never uploaded. The cloud snapshot is limited to 50 MiB.

Uploads use Dropbox's revision checks. If another Mac uploads first, the app
downloads that revision and merges again, up to three attempts. An unchanged
library needs no upload. Games are validated before any cloud write and before an
atomic local transaction. Corrupt files, failed authorization, or network errors
are reported without replacing local data. Only a confirmed missing cloud file
starts a new repository.

If cancellation or a connection failure happens after Dropbox accepted an upload,
the uploaded games may already be present. Merge again to reconcile safely. If
local games change during an upload, the result asks for another merge to include
the newer games. Merging is manual; there is no background polling.

Sign-in uses native browser authentication with PKCE and verified callback state.
Refresh credentials are stored in this Mac's Keychain, and access tokens stay in
memory. Dropbox controls cloud storage and account access. Disconnect does not
revoke other Macs' sessions; account-wide revocation is available in Dropbox.

## Verification

`make test-dropbox` checks authentication with fake token responses, portable
snapshot validation and SQLite rollback, duplicate merging, original annotation
retention, simultaneous cloud updates, API error handling, and retry behavior.
These tests use temporary libraries and fake credentials, not your Dropbox data.
`make test` also runs these checks alongside the existing board and game suites.

Live verification on October 20, 2026: the configured app completed Dropbox
authorization and uploaded three saved games. A second merge downloaded the
cloud library successfully and reported zero additions on either side, with
three games still in Dropbox. The full test suite and strict app code-signature
verification passed. Cross-Mac concurrency is covered by automated simulations;
a second physical Mac has not been connected during this check.

Implementation references:
[Dropbox OAuth guide](https://docs.dropboxapi.com/dropbox-api/docs/oauth),
[Dropbox HTTP API](https://www.dropbox.com/developers/documentation/http/documentation),
and [Dropbox's custom-scheme PKCE guidance](https://community.dropbox.com/en/discussion/730049/dropbox-custom-url-scheme).
