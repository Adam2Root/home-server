# From a dead PC to a home server

This is how an old PC that would not show a picture became a server that stays on all day. I wrote it in the order things happened, mistakes included, because the mistakes are the part worth reading. It comes from the notes I kept while building. Where I didn't check something, I say so.

## 1. The PC

It was an old PC from a family member. It powered on, but there was no picture and the mouse didn't work.

| Part | Details |
|---|---|
| Motherboard | ASUS PRIME Z390-P |
| Processor | Intel i7-9700K, with built-in graphics |
| Memory | 16 GB DDR4 |
| System drive | 1 TB NVMe |
| Data drive | 3 TB WD Red hard disk |
| Graphics card | GTX 1660 Super (removed later, see step 4) |
| Cooler | Corsair liquid cooler |

What I wanted: a machine that stays on, runs a media server and a few scheduled jobs, and that I can reach from anywhere over a private network.

## 2. No picture

I started with the cheapest checks that break nothing, and only moved on when one of them failed.

1. **The mouse.** It worked on another PC and I tried every USB port. Not the mouse.
2. **The memory.** I moved the RAM stick from slot 4 to slot 2 and the board woke up. It hadn't been seated properly.
3. **The beep code.** One long and three short beeps, which usually points at graphics.
4. **The graphics card.** I tested it in another PC and it worked there.
5. **The BIOS.** I cleared the CMOS. That wipes the BIOS settings back to defaults, either by taking out the power and the small battery or with the clear jumper on the board. The screen and the mouse came back.

So it was the BIOS from the start. Three things worked together: the RAM sitting properly, the graphics card out (so the PC ran on the processor's built-in graphics) and the CMOS reset. I never found out which BIOS setting was wrong.

If a PC shows nothing, reseat the parts, test them in another machine and clear the CMOS before you replace anything or buy anything.

## 3. Installing Ubuntu Server

- Ubuntu Server 26.04 LTS. I wrote it to a USB stick with balenaEtcher and installed from that.
- Remote access first, then system updates and the time zone.
- Docker from Docker's own package repository (engine, command line, compose). `hello-world` ran.
- Tailscale, so the server, my PC and my phone share a private network. That means I can reach the server from outside the house without opening a port on the router.
- A firewall, switched on from the start.

Two things I didn't expect:

- The installer made the system volume only **100 GB** of the 1 TB drive. Growing it later took one line (`lvextend`).
- Services and Claude jobs got **their own limited users**, none in `sudo` or `docker`, so a mistake in one of them can't turn into root.

## 4. The graphics card fails

A few days after the first setup the server stopped answering. It had power and lights, but it never reached the BIOS or Ubuntu.

- The graphics card was the cause, so I took it out. The server uses the processor's built-in graphics now, and that also does the video conversion for the media server.
- It still wouldn't start at first. The reason was **a second memory stick I had added during the repair**. It hid the real fix. Without it the BIOS opened.
- Ubuntu started but had **no network**. Removing the card had renamed the network port (`enp4s0` became `enp3s0`), so the saved network settings pointed at a port that no longer existed. I fixed the name in the netplan file and ran `netplan apply`. The network cable was also unplugged.
- The BIOS didn't keep its settings or the time. I suspect the clock battery (CR2032) but haven't tested it.
- A second 8 GB memory stick didn't work either, so I'm staying on 16 GB for now.

What I took from this: change one hardware thing at a time. Adding or removing a card can rename the network port. And a BIOS reset can leave the clock months behind, which is how two timed jobs once ran in the middle of the afternoon (see the [troubleshooting log](troubleshooting.md)).

## 5. The old disk is bad

The 3 TB disk was supposed to hold my backups and my media. Before I trusted it with anything, I tested it.

- SMART said **PASSED**. But the raw counters showed 62 pending sectors, which are places the disk failed to read, and later 37.
- So I ran a full write and read-back test (`scripts/backup/03-disk-test.sh`), three times. The second and third runs both began failing at the same place, about 76% in, and then the disk stopped answering. A loose cable would not fail at the same place twice, and the cable error counter was zero.
- Verdict: the disk is faulty. I don't use it.

This sucks, because it means I have no backup yet. But it is a lot better than the alternative. Without the test I would have formatted the disk, copied my backups onto it and felt safe. I would have found out it was broken on the day I needed to restore something, and by then the original could be gone too. A backup on a failing disk is worse than no backup, because you believe you have one.

So test a disk before it holds the only copy of anything. "SMART PASSED" alone is not enough. Look at rows 5, 197 and 198 of `smartctl -A`, and when millions of errors show up at once, read the kernel log and look for `disable device`.

## 6. What runs now

- A night job that tidies my study notes, with a validator that accepts or rejects whatever Claude changed.
- A morning report with mail, calendar, tasks and security news, using read-only tools.
- Monitoring with Uptime Kuma, and phone alerts through ntfy.
- A media server (Jellyfin) and an ebook library (Kavita), each as its own limited user with read-only media.
- Notes sync. All my notes live in Obsidian, and the server keeps its own copy with Obsidian Headless Sync, running as a limited user.

I explain why it is built this way in the [security model](security.md).

## 7. Still open

- **No backups.** Everything lives on the one NVMe drive. The backup scripts (encrypted, with a test restore) are written and tested with fakes, but they need a healthy second disk. Other old drives are the next candidates.
- The BIOS clock battery.
- Memory above 16 GB.
- I've run the tests on Windows with Git Bash, not yet on Linux.
