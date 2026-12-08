---
guides: [setup]
---

# Notion Audit

The **Notion Audit** tool reads the policies and registers a team keeps in Notion,
as evidence for a SOC 2 or ISO 27001 readiness review: which policies exist,
who created and last edited each and when, what they say, and, in a register
such as a policy list or a risk register, each entry's owner, approver, review
date and status. In a wiki it reads who verified each page and when that
verification lapses. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Notion limits what Pion can do

Pion reaches Notion's API at `api.notion.com` with the **API token** of an
**internal connection**: a bot of the workspace's own, which sees only the
pages and databases shared with it, and their child pages. Pion keeps the token
in this Mac's Keychain and sends it as `Authorization: Bearer …`, only to
`api.notion.com`.

Two things limit Pion: the connection's **capabilities**, and the **content
shared** with it.

| Setting | What to give |
| --- | --- |
| **Capabilities** | **Read content** only. Leave **Update content**, **Insert content**, **Read comments**, **Insert comments**, **View sessions and interact with agents** and **Edit selected agents** off. |
| **User capabilities** | **User information without email addresses**, so results name who created and last edited each policy. Without it, people appear as IDs. |
| **Content access** | Only the pages and databases that hold policies and registers, such as the policy library and the risk register. Sharing a page shares the pages under it. |

Don't give it **User information with email addresses**: the tools never need
an address. check-access says when the connection reads them.

Use an internal connection rather than a **personal access token**. A personal
token acts as the person who made it and reaches everything they can in
Notion, not only what is shared with a connection. check-access says when the
token acts for a person: a personal access token, or a public connection
someone authorised.

Notion does not tell Pion which content capabilities the connection holds, so
check-access cannot warn about **Update content**, **Insert content** or the
agent capabilities: check them yourself.

**Limits.** Notion allows a connection an average of three requests a
second, or ten on Business and Enterprise plans, and refuses the rest for a
while. Naming people takes one request per
person, at most 25 for each read.

## Setting it up

1. **Make the connection.** You need to be a Notion **workspace owner**. Open
   the Developer portal at
   [app.notion.com/developers/connections](https://app.notion.com/developers/connections),
   choose **New connection**, name it **Pion**, choose **API token** under
   **Authentication method**, and choose **Create connection**. Create it while
   the workspace with the policies is the one you are in: a connection cannot
   move to another workspace.
2. **Set its capabilities.** On the connection's **Configuration** tab, tick
   only **Read content**, leave the comment and agent capabilities off, and
   choose **User information without email addresses**.
3. **Share the policies.** On its **Content access** tab choose **Edit
   access** and pick the policy pages and databases. Anyone who can edit a page
   can also add the connection from the page's **•••** menu, under
   **Connections**.
4. **Add the tool** with the **API token** from the **Configuration** tab.

Then ask an agent to run **check-access**.

**Token expiry.** A new connection's token never expires unless its **Token
expiration** is set. If you set one, Notion emails the connection's owners
before it expires; choose **Refresh** on the **Configuration** tab, and enter
the new token in **Settings → Tools**.

**To revoke Pion's access**, choose **Refresh** on the **Configuration** tab
and let the old token lapse, remove the content on the **Content access** tab,
or delete the connection.

## What agents can do

- `find-policies` searches the titles of the pages and databases shared with
  the connection, for "policy" or the words asked, newest edit first, up to
  100. It lists who created and last edited each and when, and flags pages not
  edited for over a year.
- `policy-page` reads one page: who created and last edited it and when, its
  properties, such as owner, status and review date when it sits in a
  database, or who verified it, when, and until when in a wiki, and its text, up to 20,000 characters or as many as asked, up to
  100,000.
- `policy-register` reads a database of policies or risks, up to 200 entries
  or as many as asked, up to 500. It reads the columns whose names say what
  they hold: a person column named owner, one named approver, a date column
  named review, a date column named approved, a status column, and in a wiki
  its **Verification**. It flags entries without an owner or review date,
  reviews that are late, and wiki pages that are unverified or whose
  verification has expired: a date named "next" or "due" is late once it has
  passed; any other review date is late when it is more than a year old. The
  result says which columns it read.
- `check-access` tries each read once; see below.

## When something does not work

Ask an agent to run **check-access**. It asks Notion who the token is,
searches for one shared page, reads that page's text and lists a few of the
workspace's people, and says what to change for each that fails.

- **"did not accept the token"**: it is wrong, has expired or was refreshed,
  or the connection was deleted. Copy the current token again.
- **"may not read content"**: tick **Read content** on the connection's
  **Configuration** tab.
- **"no page is shared with the connection"**: share the policy pages on its
  **Content access** tab. Notion's search can take a while to show newly
  shared pages.
- **"may not read user information"**: choose **User information without
  email addresses** on the connection. A personal access token keeps the
  capabilities it was made with; use an internal connection instead. The other
  reads still work, with people as IDs.
- **"This token acts for" a person**: the token is a personal access token or a public
  connection, not an internal connection owned by the workspace. Make an
  internal connection as above.
- **"rate limiting"**: wait before trying again.

A page or database the tools say they cannot find is usually not shared with
the connection.

## Caveats

- Notion's search matches titles only, and can miss pages it has not indexed
  yet. A policy not found is not proof that none exists: look in the shared
  pages, or ask for the page by its ID.
- Notion keeps no version history that Pion can read. A page's last edit shows
  that someone changed it, not that it was reviewed or approved. Review
  evidence comes from a wiki page's verification, which shows only the latest
  one, from a register's columns, or from what the page says.
- A register's flags depend on its column names. When the result shows the
  wrong columns, or none, rename the columns to say what they hold, such as
  **Owner** and **Next review**, or read each entry with `policy-page`.
- A database with more than one data source is read one data source at a
  time; the result names the others.

## What to check on a live account

These follow Notion's documentation, but were tested only against stand-ins:

- that check-access's people step is refused when the connection has no user
  information;
- that `policy-register` reads a database given by the ID in its Notion
  address;
- that a page's text includes what its child pages hold, when they are shared
  too.
