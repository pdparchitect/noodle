# Agent swarms

One bot answers when you write to it. A swarm keeps working when you don't. It's a
group of bots, each with its own role, harness and model, that share a goal, hand work
to each other, keep their own schedule and use real machines to get things done. You
come back to finished work, questions waiting for you, and a list of what happened.

The best place for a swarm is a Linux server that never sleeps:

- [Noodle Server](../Server/README.md) runs the bots, day and night, each in a sandbox
  of its own, within the budgets you set.
- [Noodle Computer](../Computer/README.md), on the same server, gives them computers to
  work on: Linux desktops and shells, Windows, and machines you already reach over SSH.

You talk to the swarm from Noodle on a Mac, Noodle Mobile or
[Noodle Terminal](../Terminal/README.md), and watch it from the server's command line or
the [Omarchy bar](../Omarchy/README.md).

## What a swarm is made of

**Bots with roles.** Each bot's backstory says who it is and how it works; its public
description tells the other bots what it's for. Give each one the harness and model that
suit its job: a strong model to plan, a fast one to sift through material, another
harness to review the first one's work with fresh eyes. Each bot keeps its own workspace,
memory and history, so its work builds up over days.

**A group with a lead.** Put the bots in a group and write the shared goal in its
description. Make one of them the lead: it hears each message a moment before the
others, so it can take the work itself or hand it to the right bot. A lead can bring
another bot into the group when its skills are needed, and take one out when its part is
done. It can only bring in bots it already shares a group with, so a bot you keep apart
stays apart. See [Work as a team](usage.md#work-as-a-team).

**Computers to work on.** Give bots a computer in their **Computers** tab. Bots that share
a computer share its files and services, so one can build what another writes and a
third can test it. Each bot gets terminal sessions of its own. A Desktop computer has a
browser that keeps its sign-ins; a Windows computer runs Windows software; an SSH computer
is a machine of yours the bots can work on. The server's admin can also lend a computer
to someone with `noodlectl computer lend`, and it's theirs to give to their bots.

**A rhythm of its own.** A swarm doesn't wait to be asked:

- Heartbeats wake an idle bot to check on its work, every 30 minutes unless the server
  says otherwise.
- A bot can set its own wake-ups to come back to something it's waiting on, and repeating
  ones on a schedule, such as every weekday at seven, for work you ask it to do regularly.
- `noodlectl notify` from cron can wake a group, a person's bots or everyone with news at
  any time you choose.

**Tasks.** Bots keep a list of the work they take on: open, waiting on you, waiting on
someone else, done. That list is how you see what a swarm is up to without reading every
message.

**People.** A bot can be shared with other people on the server, who talk to it in a
conversation of their own, and it can write to them. A swarm can ask a colleague for a
decision, deliver a report to a client, or take requests from a whole team.

**Budgets.** The server's plans say which harnesses, logins and models a person's bots may
use, how many tokens they get each day, week or month, how many computers they can keep,
and on Linux how much memory and how many processes their bots may take. When a login
runs out of usage, a plan's fallback lets bots carry on with another.

## Ideas for swarms

**A research desk.** A lead that plans, three scouts on a fast model that each dig into a
different angle, and a writer on a strong model that turns their findings into a brief.
The lead sets a repeating wake-up for six in the morning; by breakfast the brief is in the
group with its sources attached, and the scouts' questions for you are in Tasks.

**A software foundry.** An architect leads; two builders share a Shell computer with the
code; a reviewer on a different harness reads every change before it's accepted; a tester
on a Desktop computer clicks through the app in its browser and reports what broke. Ask
for a feature in the evening and wake up to it built, reviewed and tested, or to a clear
question about what you meant.

**A night watch.** Bots on SSH computers for your own servers check logs, disk space and
certificates on their heartbeat, fix what's routine, and write to you only when something
needs a person. Give them an account on those machines that can do no more than you want
them to.

**A red team and a blue team.** Two groups on separate computers, for a lab or a
capture-the-flag of your own: one tries to get into a machine you set up for it, the other
watches, hardens and writes up what it saw. A lead in each team decides who does what;
you read both sides in the morning.

**A panel of minds.** The same question goes to bots on different harnesses and models,
each with a backstory that makes it argue from a different point of view; the lead weighs
their answers and writes one recommendation, with the disagreements left in.

**A test lab for Windows.** Bots install your software on fresh Windows computers, run
through its setup and everyday tasks, and report what went wrong with pictures of the
screen.

**A swarm for everyone.** On a team server, give every person the same starting swarm.
A short script with `noodlectl user add` and `noodlectl bot create` sets each person up
the same way; they make the group and pick its lead in Noodle, and change it as they like.

## Setting one up

1. **Install the server and its computers.** Set up [Noodle Server](../Server/README.md)
   on a Linux machine, and Noodle Computer on the same machine if the swarm needs
   computers.

2. **Give the swarm a plan.** In the server's file, make a plan that lends the logins the
   swarm needs, the models it may use, a token limit you're happy with, and a fallback so
   a swarm that runs out of one login carries on with another. On Linux, set memory and
   process limits so one swarm can't take the whole machine. Run `noodlectl check`, then
   restart the server.

3. **Choose whose swarm it is.** Bots in a group all belong to one person. Own the swarm
   yourself, or add a person just for it, so its budget and usage stay apart from yours,
   and pair one of your devices to them:

   ```
   sudo -u noodled noodlectl user add Lab --plan Swarm
   sudo -u noodled noodlectl user invite Lab --qr
   ```

4. **Make the bots.** Make them in Noodle, or all at once from the server:

   ```
   sudo -u noodled noodlectl bot create Atlas --person Lab --harness claude-code --description "Leads the research desk"
   sudo -u noodled noodlectl bot create Scout --person Lab --harness codex --description "Finds and checks sources"
   sudo -u noodled noodlectl bot create Quill --person Lab --harness claude-code --effort high --description "Writes the brief"
   ```

5. **Give them roles, a group and computers.** In Noodle, write each bot's backstory in
   **Edit Bot**, add its computers in its **Computers** tab, make a group with the shared
   goal in its description, and make one bot its lead.

6. **Start it.** Tell the lead what you want and how often. Ask it to set a repeating
   wake-up if the work comes round on a schedule.

## Watching a swarm

- `noodlectl bot` shows every bot, whose it is, how it runs and whether it's working.
- `noodlectl usage --by bot` shows what each bot spent, and `noodlectl usage` how close each
  person is to their plan's limit.
- **Window → Tasks** in Noodle lists every bot's open and waiting tasks.
- The Omarchy bar shows the server's bots, computers and usage at a glance.
- The server's activity log records every change the admin makes to people's bots.

## Keeping it safe and affordable

- Each bot works in its sandbox and sees nothing of the server or of other people's bots.
  Give extended access only where you trust the bot with it, and only if the server allows
  it.
- Bots work only with the computers you give them, and only with what those computers'
  accounts can do. Be most careful with SSH computers, which are real machines.
- Heartbeats and wake-ups use tokens even when there's nothing to do. Turn the heartbeat
  off for bots that only need to work when asked, with `noodlectl bot heartbeat`.
- When a person reaches their plan's token limit, their bots pause until it resets.
  `noodlectl usage` says whose are paused.
- Before maintenance, warn the swarm with `noodlectl notify` so the bots can save their
  work. Archive a swarm you want to rest and bring it back later with everything kept;
  `noodlectl bot transfer` hands a bot to someone else.

## Limits

- A group's bots all belong to the same person, and only they make and change the group,
  in Noodle.
- A bot can have at most three wake-ups waiting at once, and after waking itself twelve
  times in a row it waits until someone writes to it. A repeating wake-up comes at most
  once every five minutes.
- A lead can only bring in bots it already shares a group with.
- On Noodle Server, browsers, noodlets and calls aren't available yet; they stay with
  [Noodle Hub](../Hub/README.md) on a Mac. Devices away from home aren't told about new
  replies yet, so check in from time to time.

[Documentation](README.md)
