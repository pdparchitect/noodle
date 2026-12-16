# Connect tools

1. Open **Settings → Tools → Add Tools**.
2. Choose a service, or **Custom MCP…** to enter the web address of a service
   not in the list.
3. Complete sign-in in your browser. For a service that gives you an API key or
   token instead, choose **Token** under **Sign-in** in Custom MCP, paste it, and
   enter the header the service expects it in, such as `Authorization` or
   `x-apikey`. For a service that gives you a client ID and secret, choose
   **Client ID & Secret** and enter its token URL, any scope it needs, and both
   values. Change them later with **Change Token…** or **Change Credentials…**.
4. In **Settings → Tools**, click **Assignments** beside the connection.
   Search by name or description and switch access on or off for each bot.
   Each change saves immediately.

You can also add the connection under **Tools** when creating or editing a
bot, then save.

**New** in the bot's tool picker opens the same flow. Connections are saved
separately; cancelling the bot editor leaves the connection unassigned.

## Accounts and permissions

On a Server, an administrator can prepare a connection for you, including any required
domain, tenant or client ID. This does not sign you in. Complete browser sign-in from
the connection in your connected Noodle app. A connection can be assigned to a bot
before sign-in; the assignment does not authenticate it.

Add separate, clearly named connections for different accounts. Each has its own
sign-in. Reconnecting can change the account while keeping bot assignments.
Editing a connection's instructions affects every bot assigned to it.

Assigned bots can use the permissions you approved at sign-in without asking you
again for each use, except for tools the service marks as destructive, such as
suspending a user or deleting something. A bot's call to one of those waits under
**Approvals** at the top of the sidebar, and in a notification, showing exactly
what it will do and why the bot asks; it runs only once you approve it, and the
bot hears how it went. Noodle must remain open. Removing an assignment stops future
access; removing a connection deletes its sign-in from this Mac. Revoke access at
the provider too when needed. If a change timed out, check whether it happened
before trying again.

## Supported services

Custom connections sign you in through your browser, send an API key or token
you paste, or exchange a client ID and secret for access tokens. Noodle keeps keys
and secrets in Keychain on a Mac. Services that run as a program on your Mac are not
supported. The Hub's tool picker offers browser sign-in; a Server's administrator can also
add tokens and client credentials with
[`noodlectl tool`](../Server/README.md#managing-tool-connections), check a connection,
and assign it to one person's bots.
Providers may restrict accounts or plans.

Noodle Server on Linux supports browser sign-ins once its administrator enables
[tool sign-in](../Server/README.md#signing-in-to-tools-on-linux). It keeps those sign-ins
encrypted on the server, including tokens and client credentials entered by its
administrator. Without the server's key, sign-in and credential storage are refused;
connections requiring no sign-in still work. Browser sign-in uses a connected Noodle app;
it is not offered through `noodlectl` yet.

Some connections, such as Pipedream, give access to several services at once.
Assigning one to a bot grants access to all of them; check the intended service
and account before acting. For Pipedream, choose its entry in the list and
complete any extra account steps in your browser. Zapier is not in the list and
cannot be added.

### Google Workspace (Experimental)

Each service is a separate connection, and you can connect several accounts:

| Service | What bots can do |
| --- | --- |
| Gmail | Read mail, create drafts, manage labels. Bots cannot send mail. |
| Google Docs | Read and edit documents; use Drive to find or create them. |
| Google Drive | Find, read, download, create and copy files. |
| Google Calendar | Find availability and manage events and invitations. |

On Mac, leave **Client ID** blank to use Noodle's built-in client. Its preview
is open to invited testers and sign-ins expire after seven days.

To use your own Google Cloud project, open **Setup Steps** for the service.
Enable both APIs it lists, create an **iOS** client with the bundle ID shown,
and select **Use this client for an AI-powered agent**. Paste the **Client ID**
and choose **Add & Connect**. You can reuse the client for the other services
in the same app. To switch clients, edit the connection and sign in again.

Reconnect after permissions change. Revoking Google access can affect other
connections that use the same account and Google Cloud project.
Drive can change only files made available to the app, and Google's
[file eligibility rules](https://developers.google.com/workspace/drive/api/guides/drive-mcp-server-file-eligibility)
may restrict access further.

[Agent access](security.md) · [Documentation](README.md)
