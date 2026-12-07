# Troubleshooting log

What broke, how I found it and what I took from it. The first problem, the PC with no picture, has its own section in the [build story](build-story.md#2-no-picture).

## A permission check that lied

After I set file access lists (ACLs), a script said a user could not read a folder, even though that user had just written to it.

Ubuntu 26.04 ships Rust versions of the core tools, and `/usr/bin/test -r` ignored the access list. I switched to a real read (`head`, `ls`) or the Bash built-in `[ -r file ]`.

The "cannot read" results were not proof of anything either. A security check has to try the real action.

## Alerts that were "sent" but never arrived

The alert server accepted every message and a test reached my phone, yet the job alerts didn't. My phone was subscribed to a different topic, and the test that worked had been sent to the phone's topic. Test from the real sender to the real receiver.

## A disk that said PASSED

The old 3 TB disk reported SMART "PASSED". Underneath, it had 62 pending sectors, which are places it had failed to read. The formatting script stopped before it erased anything. I then ran a full write and read-back test before trusting the disk with backups, and it failed. The whole story is in the [build story](build-story.md#5-the-old-disk-is-bad). Check the raw counters (SMART rows 5, 197 and 198), not only the summary line.

## Tests that passed without testing

The disk script's tests were green far too easily. Under Git Bash, fake commands without a `#!` line didn't run the way I meant, so the script refused for the wrong reason. In another file a joined test name ran nothing and still passed.

I added the `#!` line, made every refusal state its reason, and made the run fail if a test function doesn't exist. A test you have never seen fail proves very little.

## Jobs that started at the wrong time

I asked myself what happens if the server is off at 02:00. With `Persistent=true`, systemd runs a missed job at the next boot. I changed it to `Persistent=false`, added a refusal to run when notes sync is down, and added a mark that stops a half-saved note from being processed twice.

It happened anyway. After a BIOS reset the clock was about two months behind. When the network came back, the time jumped forward and both timers fired in the middle of the afternoon. So each job now has a start condition that skips it unless the clock is synchronized and it is within 15 minutes of the set time.

"Don't catch up" and "run only at this time" are two different rules. Enforce the one you mean.

## A permission rule that did nothing

Claude Code warned that a `Write(./**)` rule was not matched. `Edit(./**)` covers writing files.

## A bot check said no

I tried to let Claude publish blog posts through a browser on the server. A security checkpoint rejected that browser ("Failed to verify your browser, Code 11"). It probably ran without graphics acceleration, but I never proved it.

I didn't look for a way around it. The check is there to keep automated browsers out, so I switched the server browser off and publish another way.
