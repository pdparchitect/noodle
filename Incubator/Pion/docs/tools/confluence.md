---
guides: [setup]
---

# Confluence

The **Confluence** tool reads the policies and procedures a team keeps in
Confluence Cloud: which pages there are, who owns each one, its current
version and every earlier one with its author, date and message, and its text.
Agents use it to show auditors that policies exist, have owners, and are
reviewed and approved on schedule, as SOC 2 (CC5.3, CC2.2) and ISO 27001 (5.2,
7.5, A.5.1, A.5.37) ask. It only reads.

The quick steps are under **Setup Steps** in **Settings → Tools**. This guide
explains them.

## How Confluence limits what Pion can do

Pion signs in as an Atlassian **service account**, an account that belongs to
your organisation rather than a person, with an **API token** that holds only
read scopes. Pion keeps the account's email address and the token in this
Mac's Keychain and sends them as HTTP Basic authentication, only to
`api.atlassian.com`, Atlassian's API gateway, for the site named by its
**cloud ID**. A token with scopes works only through that gateway, not at
`your-site.atlassian.net`.

Three things limit what the token reaches, and all must allow a read:

| Setting | What to give |
| --- | --- |
| **Confluence role** | **User**, in Atlassian Administration. Not an admin role, and no other app. |
| **Space access** | The **Viewer** role in each space that holds policies or procedures, and nothing in the rest. Where the site still uses the older space permissions, only **View**. |
| **Token scopes** | `read:space:confluence` (spaces), `search:confluence` (finding pages), `read:page:confluence` (a page, its versions and restrictions) and `read:user:confluence` (the names behind owners and authors). No write or delete scope. |

A page restricted from viewing stays hidden even inside a space the account
can view, unless the account is added to that page's restrictions. Results
then leave it out without saying so: check-access lists the spaces the account
sees, so you can confirm they are the right ones.

Every organisation has five service accounts free, and they take no Confluence
licence. If none is free, a person's own token with the same scopes works the
same way, but reaches everything that person may see.

**Tokens expire.** Atlassian makes each token last at most a year. Note when
it does, and make a new one before then.

**To revoke** the token, open the service account in **Atlassian
Administration › Directory › Service accounts** and choose **Revoke** under
**Credentials**; it stops working within ten minutes. Deleting the service
account removes its tokens too.

## Setting it up

1. **Make the service account.** In [Atlassian
   Administration](https://admin.atlassian.com), open **Directory › Service
   accounts** and choose **Create a service account**. Name it for Pion, and
   for Confluence give it the **User** role and nothing else.
2. **Let it view the policy spaces.** In each space that holds policies or
   procedures, open **Space settings › Users**, choose **Add people**, and give
   the service account the **Viewer** role. Where the site has not moved to
   roles yet, give it only **View** under **Space settings › Permissions**.
3. **Make its token.** Back in **Directory › Service accounts**, open the
   account and choose **Create credentials › API token**. Set an expiry, then
   select only the four scopes above. Copy the token; Atlassian shows it once.
4. **Find the cloud ID.** Open `https://<your-site>.atlassian.net/_edge/tenant_info`
   in a browser and copy the `cloudId` it shows. In Atlassian Administration
   it is also the ID after `/s/` in a site's address. It is not the
   organisation ID.
5. **Add the tool** with the cloud ID, the service account's email address and
   the token.

Then ask an agent to run **check-access**.

## What agents can do

- `spaces` lists the current spaces the account sees, or those with given
  keys, with each one's owner and when it was made. An owner whose account is
  inactive or closed is marked: a policy space whose owner has left is a
  finding.
- `find-pages` searches pages by space, label, title or words in the text,
  oldest change first, up to 200. Each page shows when it last changed, and
  pages not changed within the review period, a year unless asked otherwise,
  are marked overdue; it can also list only those.
- `page` reads one page: its owner and who made it, its current version with
  that version's author, date and message, its labels, whether the page itself
  restricts viewing or editing, its link, and its text, up to 20,000
  characters unless asked for more or less.
- `page-versions` lists a page's versions, newest first, up to 500, with each
  one's author, date, message and whether it was a minor edit, and counts
  those in the last year: the record of how often the policy is reviewed.
- `check-access` tries each read once; see below.

## When something does not work

Ask an agent to run **check-access**. It lists up to 25 spaces the account
sees, searches for one page, reads that page and its versions, and looks up
its author's name, then says for each whether it works and, if not, what to
change. It also says when the account's space role lets it edit pages, which
Pion never needs.

- **"did not accept the token"**: Atlassian answers this way for a wrong email
  or token, an expired or revoked token, and a token without the scope that
  read needs. Make a new token with the four scopes.
- **"may not use Confluence on this site"**: give the service account the
  Confluence **User** role.
- **"has not found it"**: the cloud ID is wrong, perhaps the organisation ID
  was entered instead.
- **"finds no pages"** or a page it **has no page** for: give the account the
  **Viewer** role in that space, or add it to the page's restrictions.

## Caveats

- **An edit is not an approval.** Confluence records who changed a page and
  when, not who approved it. Agents cite a version's message, such as "Annual
  review, approved by the CISO", or the page's own approval record, and say
  when there is none. A review that changed nothing leaves no new version.
- **Last changed includes small edits**, such as a fixed typo, so a page can
  look reviewed when it was not: `page-versions` shows which changes were
  minor.
- **Restrictions shown are the page's own.** A parent page can restrict it as
  well; that is not shown.
- Only Confluence Cloud is supported.

## What to check on a live account

These follow Atlassian's documentation, but were tested only against
stand-ins:

- that a token with only these scopes can search through the older search
  API with `search:confluence`;
- that the names behind account IDs come back for a service account, which
  depends on the site's profile visibility settings;
- that a page's restriction state is answered for every page; the tool says
  "not read" when it is not.
