# Harness setup

A harness is the agent program behind each bot. Noodle supports Codex, Claude
Code, Vercel FX, Grok Build, Muse Code, OpenCode v2, Google Antigravity,
GitHub Copilot, and Devin, using your own account, plus the experimental Apple Intelligence harness,
which comes with Noodle and runs on your Mac.

Noodle keeps its own sign-in for each harness, separate from the one the
harness uses in Terminal and from a Noodle Hub on the same Mac, so signing in or
out in one never signs the other out. Sign in once in Noodle, even if the
harness is already signed in on this Mac. To sign out, or to sign in to another
account, click the harness's sign-in status and choose **Sign Out** or **Sign In
Again**; bots that use the sign-in pause until you sign in again.

The first time you open Noodle with no bots, the welcome offers Codex by
OpenAI, Claude by Anthropic, Muse by Meta and Grok by xAI; the other harnesses
are set up in Settings. Choose one: Noodle downloads the
harness if needed and opens sign-in; **Back** returns to the accounts. Once
you are signed in, Noodle makes a team on that account, a personal assistant,
a full-stack developer and a researcher, each with a name, avatar and role.
**Continue** opens their **Team** group and sends them a welcome, so they
introduce themselves. **Not Now** closes it; the empty window keeps a **Set Up Your First
Bot** button, and **Help → Welcome** opens it at any time. Once you have bots,
the welcome only sets up the account you choose and returns you to your
conversations. Everything it does is also available in Settings, as described
below.

Settings lists only the harnesses that are turned on. A new install starts
with the four the welcome offers. To change them, open **Settings → Harness**
and choose **Choose Harnesses…**. A harness that is off is left out of every
harness list, and its bots do not start until it is turned on again. On a
Noodle Hub, a harness that is off is not lent to anyone.

To let Noodle install a harness:

1. Open **Settings → Harness**.
2. Choose **Install** beside your provider. Noodle downloads the provider's
   current release from the provider's own servers.
3. Sign in using the option below.

The row then reads **Installed by Noodle**. See
[Harnesses installed by Noodle](#harnesses-installed-by-noodle).

To install a harness yourself:

1. Open **Settings → Harness**.
2. Choose **Install Manually…** beside your provider and run the displayed
   command in Terminal.
3. Return to Noodle and choose **Check Installation**.
4. Sign in using the option below, then choose **Check Again**.

| Harness | Sign in |
| --- | --- |
| Codex, Claude Code, FX, Grok Build, Muse Code, Copilot, Devin | **Sign In** in Noodle |
| OpenCode v2 | Works without an account on OpenCode's free models. For your own providers, **Sign In** shows a command to paste into Terminal. |
| Antigravity | **Sign In** shows a command to paste into Terminal; follow its Google sign-in there. |
| Apple Intelligence | Turn on Apple Intelligence in System Settings on a supported Mac running macOS 26 or later. No separate install or sign-in. |

Once a harness is found, create a bot and choose its model and, where available,
reasoning effort. Every bot starts with restricted access; once you
[turn on unrestricted access](security.md), you can give it to a bot in
**Settings → Bots**.

You can change a bot's model, harness or access at any time. A new model on the
same harness continues the same session. A bot moved to another harness or
access mode starts a fresh session there, then catches up from the conversation
and its workspace on its next turn and carries on with unfinished work.
Details it only remembered privately in the previous session may be lost.

Apps connected to ChatGPT or Claude.ai are off by default for Noodle bots. Turn
on **Apps** beside a bot in **Settings → Bots** to allow them. This setting is
separate for each bot and harness; [account apps](security.md#account-apps)
explains what it covers.

## Profiles

Claude Code, Codex, FX, Grok Build, Muse Code, OpenCode, Antigravity,
Copilot, and Devin can each be signed in to several accounts at once. Under the harness in **Settings → Harness**,
choose **Profiles**, then **Add Profile…**, name it, and choose **Sign In…**
beside it. Noodle shows a sign-in code and a button for the sign-in page. Claude
Code and Devin instead open their sign-in page in your browser. For Antigravity, Noodle
shows a command to paste into Terminal; run it, then choose **Check Again**.

Choose the profile for a bot in **Edit Bot → Harness → Profile**; the row appears
once that harness has a profile. **Default** is the sign-in in the harness's own
row in **Settings → Harness**, shown with the Codex, Claude Code, Copilot or Devin
account it is signed in to. Click a profile's sign-in status in **Profiles** to sign it out
without deleting it.

- Grok Build sign-ins expire after seven days; sign the profile in again from
  **Profiles**.
- An unrestricted bot does not use your usual settings for its harness (in
  `~/.claude`, `~/.codex`, `~/.grok`, `~/.config/muse`, `~/.gemini`,
  `~/.copilot` or `~/.config/devin`), and does not continue conversations started there. An
  unrestricted Antigravity, Copilot or Devin bot also does not see files in your home folder by their usual `~` paths,
  such as `~/.gitconfig` or `~/.ssh`.
- A Codex or Claude Code conversation starts again when you change the bot's
  profile.
- The model list in the bot editor comes from the Default sign-in.
- Deleting a profile signs it out of Noodle and moves its bots back to Default.
- Apple Intelligence has no sign-in.

## OpenCode v2

Install OpenCode with [OpenCode's v2 installer](https://opencode.ai/v2/docs):

```sh
curl -fsSL https://opencode.ai/v2/install | bash
```

Choose **Check Again** after installing, then **Sign In** for your own providers. Version 1 and copies
installed through package managers are not supported. Choose a model as
`provider/model`.

A restricted OpenCode bot uses the API keys and accounts you signed in with in Noodle, but
not your global OpenCode settings, plugins, MCP servers or conversations. Put
custom provider settings in `opencode.json` in the bot's workspace; their models
appear in **Edit Bot → Harness → Model**. Keys set only in your shell environment
are not available to restricted bots. Models that need no provider sign-in also
work.

## Antigravity

Install Antigravity with [Google's installer](https://antigravity.google/docs/cli/install):

```sh
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

Reasoning effort is part of each Antigravity model's name, so there is no
separate effort setting. Antigravity runs without asking for tool approvals; a
restricted bot is still limited to its workspace. It cannot be interrupted
mid-turn: an urgent message is handled as soon as the current turn ends.

## Copilot

Install Copilot with [GitHub's installer](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli):

```sh
curl -fsSL https://gh.io/copilot-install | bash
```

Copies installed with npm or Homebrew are not supported. **Sign In** shows a
GitHub code and a button for GitHub's sign-in page. The models offered are the
ones your Copilot plan includes; Copilot has no separate effort setting.

## Devin

Install Devin with [Cognition's installer](https://docs.devin.ai/cli):

```sh
curl -fsSL https://cli.devin.ai/install.sh | bash
```

Copies installed with Homebrew are not supported. **Sign In** opens Devin's
sign-in page in your browser. The models offered are the ones your Devin
account allows; each model's reasoning level is part of the model, so there is
no separate effort setting. Devin has no setting to turn off the usage reports
it sends to Cognition; whether it sends them is a setting of your Devin account.
Bots don't load the plugins and MCP servers you added to your Devin account.
Playbooks your account or organization requires still load into every Devin
bot; remove them in Devin's web app if your bots should not use them.

## Harnesses installed by Noodle

Noodle installs a harness only when this Mac does not already have it, and keeps
its copy out of your home folder and Terminal.

- **Your own installation always wins.** If you later install the harness
  yourself, Noodle uses yours and deletes its copy the next time it starts.
- **Your sign-in stays.** Switching between Noodle's copy and yours does not
  sign Noodle out.
- **Updates.** Noodle checks every six hours and installs newer releases itself.
  Turn off **Update harnesses installed by Noodle automatically** in
  **Settings → Harness** to update by hand with **Update**. Noodle never updates
  a harness you installed yourself. Running bots keep their version until
  restarted. If a new release does not work with Noodle, Noodle goes back to the
  previous version and skips that release.
- **Remove** deletes Noodle's copy. Bots on that harness stop working until it
  is installed again, by Noodle or by you.
- **Verification.** Noodle checks every download is genuine before running it
  and discards any that fails.

## If setup fails

- **Not installed:** use the installer shown in Noodle. Other ways of installing
  may not be detected.
- **Sign-in status unknown:** choose **Check Again**. Unknown does not mean
  signed out.
- **Update required:** for a harness installed by Noodle, choose **Update**.
  Otherwise follow the update instructions in Settings and check again.
- **Install failed:** the row shows the reason. Choose **Install** to retry, or
  **Install Manually…**.
- **Update check failed:** choose **Check Again** to retry. The installed version
  stays visible while the latest version is unavailable.
- **Bot fails to start:** fix the reported installation, account, or service
  error, then choose **Kick** for that bot in **Settings → Harness** or from the
  bot's sidebar menu. Review any recovery confirmation before proceeding.

When Codex has trouble connecting, affected bots show an amber **Reconnecting…**
with the elapsed time in **Settings → Harness → Codex**. You can wait or choose
**Kick**. After ten minutes without progress Noodle restarts the bot and carries
on with its unfinished work, up to twice; after that it waits for you to choose
**Kick**.

Provider usage limits apply in either access mode. Under **Settings → Harness →
Profiles**, open a profile's **…** menu and turn on **Use for Usage Retries** to
let bots on that harness use it when another login runs out of usage. To allow
the **Default** login, use the **…** menu in the harness's main row. Every login
starts with this option off. These retries keep the bot's model and work even
when the fallback list is off.

Separately, turn on **Use the fallback list when usage runs out** in **Settings →
Harness** to continue elsewhere after eligible profiles on the current harness
are exhausted. Use **Add Harness** to choose a harness and one of its profiles,
and add further choices in the order you want them tried. Each row's **… →
Profile** menu lets you change its profile; **Move Up** and **Move Down** change
the order.

When a bot runs out of usage, it continues on the next available choice, skipping
profiles that have also run out. Switching profiles keeps its model and session; switching
harnesses uses the new harness's default model and catches up as described above. Its saved profile stays the same,
and it returns there when usage is available again and the bot is idle. If every
choice is unavailable, the bot pauses until usage returns or you choose **Kick**.
If the temporary login runs out too, the bot retries it when that login has usage
again; it does not have to wait for its saved login. A safety stop or a pause
requiring session recovery still waits for your choice, even when the saved
login's usage returns.

A restart waits for the previous harness to stop. If you edit the bot again while
it is stopping, the next start uses your latest settings. **New Session** keeps
the existing session until the harness has stopped; if it cannot stop, your saved
session remains available.

## Apple Intelligence and local models

Apple Intelligence is experimental. Its on-device model can respond slowly, miss
earlier details, or fail tool tasks. Apple chooses and updates the model; on
macOS 27 the model picker shows the installed model and what it can do.
Private Cloud Compute is not available in Noodle.

Bots are not offered the on-device model until you add it: open
**Settings → Harness → Apple Intelligence → Local Models** and choose **Add**
beside **Apple On-Device**. **Remove** stops offering it; move bots off it first.

Apple models that support images can look at image attachments and other
images in the bot's workspace, up to 20 MiB each. Local models work with text
only.

### Import a local model

1. Open **Settings → Harness → Apple Intelligence → Local Models**.
2. Choose **Download** beside a model under **Available**. The model tagged
   **Recommended** suits this Mac's memory best. The list shows each download
   size and links to the model's details and license. **Cancel** removes partial
   files; choose **Download** again to retry.
3. Or choose **Import Model** and select an MLX Qwen2, Qwen3, Qwen3-Next,
   Qwen3.5, Qwen4 MoE, gpt-oss, Llama, or Gemma 4 chat or instruct model folder
   you have already downloaded. The folder must contain real files, not links, so copy a
   Hugging Face cache snapshot into a folder first. Qwen3.5, Qwen4 MoE and Gemma 4 support
   text only.
4. Edit a bot, choose Apple Intelligence, and select the model.

The Available list offers, smallest first: Qwen3 1.7B, Qwen3 4B Instruct (2507),
Qwen3 8B, Gemma 4 E4B, Qwen3.5 9B, Qwen3 14B, gpt-oss 20B, Qwen3.8 27B,
Qwen3.6 35B-A3B, Qwen4 35B-A3B OBLITERATED, Qwen4 35B-A3B, Qwen4 35B-A3B Uncensored,
Qwen3 Coder Next,
gpt-oss 120B, Qwen3 235B Instruct, Qwen3.5 397B and Qwen3 Coder 480B. Each says what it suits and how much memory it needs; the
largest want a Mac Studio with 192 GB or 512 GB. The list shows only the models
your Mac has the memory to run, and suggests the most capable of them. Gemma 4 is offered under
Google's Gemma terms, linked from **Details**.
Downloaded models move to **Installed**.

- Allow disk space for both the download and Noodle's copy while installing.
- Local models do not need Apple Intelligence to be turned on.
- Each bot using a model loads its own copy, so plan for their combined memory.
- Noodle limits local models to 32,768 tokens of context.
- Move bots off a model before removing it. **Remove** deletes Noodle's copy; a
  folder you imported from is left in place.
- A damaged model is listed as **Unreadable Model** so you can remove it.

### Use a remote model

Remote models run on a provider's servers with your own API key. They get the
same tools and memory as local models, need macOS 27, and do not need Apple
Intelligence to be turned on. Noodle offers:

- **OpenAI:** GPT-6 Astra, GPT-6.1 Sol, GPT-6 Luna and GPT-5.6 Terra.
- **OpenRouter** and **Vercel AI Gateway:** GLM-5.3, GLM-5.3 Flash, DeepSeek V4
  Pro, DeepSeek V4.1 Flash, Qwen3.8 Max Prime and Qwen3.8 Flash.
- **Ollama:** the models you have downloaded in Ollama on this Mac that can use
  tools. It needs no API key.
- **TensorFold:** the models a TensorFold server on this Mac serves, at its
  default address. The API key is optional.
- **Custom:** any server with an OpenAI-compatible Chat Completions API, such as
  vLLM, LM Studio, LiteLLM or llama.cpp, at the address you enter. The API key
  is optional.

1. Open **Settings → Harness → Apple Intelligence → Remote Models**.
2. Choose **Add Account**, then the provider. Give the account a name and paste
   its API key. Noodle checks the key before saving it in your login keychain.
   You can add several accounts with the same provider.
3. Turn on the models you want under the account. For a custom account, choose
   **Add Model** in its menu instead and describe the model: its ID as the
   server names it, its context and output limits, whether it accepts images and
   which reasoning levels it supports. The ID can be picked from the models the
   server lists; if the server reports a model's context, as vLLM and TensorFold
   do, picking it fills in the limits. The model must be able to call tools.
4. Edit a bot, choose Apple Intelligence, and select the model. Each model shows
   its account as a tag, and its reasoning effort can be chosen.

- For an Ollama account, choose **Refresh Models** in its menu after downloading
  another model. Noodle uses the context length set on the model, or at most
  32,768 tokens; set Ollama's context length at least that high, because Ollama
  drops the start of a longer conversation without saying so.
- For a TensorFold account, choose **Refresh Models** in its menu after serving
  another model. Noodle uses the context TensorFold reports for each model.
- The key is passed only to the bots that use the account. Only the bot's
  harness reaches the provider; the commands the bot runs stay offline.
- Usage is billed to the account by the provider.
- Move bots off an account, or off one of its models, before removing it.

### Long conversations

When a conversation grows too long for the model, Noodle leaves out or
summarizes older turns and shortens large tool results. The full conversation
stays saved, and bots can still look up older messages. If a request still does
not fit, the turn reports an error and keeps unfinished work.

[Documentation](README.md)
