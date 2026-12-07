# Security model

## The problem

I let an AI agent read my email and the security news. Sooner or later it will read a text that someone wrote to trick it. I assume that will happen, so the setup limits what a tricked agent can do.

## What I did about it

**Separate users.** Every job has its own limited user: sync, the morning report, the night notes and the media apps. None of them is in `sudo` or `docker`, because Docker access is basically root.

**Small tool sets.**
- The morning report gets no file, shell or web tools. It can only call a short list of read-only mail, calendar and task tools, picked by `report/pick-tools.js`.
- The night job gets `Read`, `Glob`, `Grep`, `Edit` and `Write` on a temporary copy of my notes. No shell, no web, no connectors.
- Both run with `--permission-mode dontAsk`, so anything that isn't on the list is refused.

**A gate between the AI and my real files.** `night/validate.js` rejects the whole run if the copy contains:
- a deleted file,
- a removed or rewritten line (unless a line in that day's note asks the AI to remove something),
- a change outside the allowed folders,
- a change to the rules files or to the daily note itself.

The script takes a snapshot before the run. Before it applies anything it checks that the real files didn't change in the meantime. Then it applies the changes and archives the note.

**Data is not instructions.** The prompts say so, but I don't rely on the prompt alone. The tool limits and the validator hold even if the model ignores it.

**Network.** The apps are reachable only from my home network and my private Tailscale network, never from the open internet.

**Secrets.** The alert topic, the monitor addresses and the sign-ins stay in files on the server and are never part of this repository.

**Failing loudly.** Every job reports success or failure. A missed run is skipped, not caught up later. A start condition refuses to run a job outside its set time or when the clock isn't synchronized. If the AI can't finish a note, the note waits until I change it, instead of being retried every night.

## Limits

- A hostile email can still distort the text of the morning report.
- A server that is switched off can't send an alert.
- The validator checks which lines survive. It doesn't check whether the new text is correct.
