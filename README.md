# My home server

I turned an old PC from a family member into a home server. It runs Ubuntu and does a few chores on a timer. It tidies my study notes overnight, writes me a morning report and sends a message to my phone when something breaks. Claude does the work, but inside tight limits, and plain scripts decide what it is allowed to change.

It started as a PC that would not show a picture. The whole story, with the mistakes, is in the [build story](docs/build-story.md). I'm still building this, so it will keep changing.

## What it does

- **Night notes, 02:00.** I write everything into daily notes by voice, so they are messy. At night Claude turns them into proper pages. It works on a copy with file tools only, and a script checks every change before anything touches my real notes.
- **Morning report, 07:30.** Mail, calendar, tasks and security news in one file. Claude only gets read-only tools. A script saves the report and sends the alert.
- **Monitoring.** Every job reports in. If one goes quiet I get a message on my phone. This is Uptime Kuma and ntfy, on the private network only.
- **Notes sync.** My notes follow me to the server, so the jobs always work on a current copy.

```mermaid
flowchart TB
    devices(["PC and phone"]) <-->|Obsidian Sync| vault
    subgraph server["Home server, Ubuntu"]
        report["Morning report<br/>read-only tools"]
        vault[("Notes vault")]
        night["Night notes<br/>Claude works on a copy"]
        gate{"validate.js<br/>checks every change"}
        kuma["Uptime Kuma and ntfy<br/>alert my phone over Tailscale"]
    end
    report -->|report file| vault
    vault -->|a copy| night
    night --> gate
    gate -->|only accepted changes| vault
    report & night -.->|heartbeat| kuma

    classDef device fill:#1f6feb,stroke:#1f6feb,color:#ffffff
    classDef store fill:#238636,stroke:#238636,color:#ffffff
    classDef job fill:#30363d,stroke:#6e7681,color:#f0f6fc
    classDef check fill:#9e6a03,stroke:#9e6a03,color:#ffffff
    classDef alert fill:#8957e5,stroke:#8957e5,color:#ffffff
    class devices device
    class vault store
    class night,report job
    class gate check
    class kuma alert
    style server fill:none,stroke:#6e7681,stroke-dasharray:5 4
```

The server also has a home page of its own: temperatures, memory, disk and uptime on the left, a service check and links on the right. I blurred the personal parts. I haven't published its code yet.

![The server's home page, with personal parts blurred](docs/dashboard.png)

## My notes live in Obsidian

Everything I write is in one Obsidian vault: my cyber study notes, my life admin and the notes for this project. Obsidian Sync keeps it on my PC and my phone. The server has its own copy through Obsidian Headless Sync, which runs as a limited user, and the night job works on that copy.

I also use the vault as the memory of the project. Chats with Claude are disposable, so every decision, every change and every open problem gets written into the notes. I can start a fresh chat and nothing is lost. This repo is built from those notes by a script, and the script blocks anything private (names, addresses, keys, tokens) before it writes a single file.

## Where things stand (7 December 2026)

- Notes sync works.
- The morning report and the night notes run on timers.
- Monitoring works and my phone gets the alerts.
- Jellyfin (films and shows) and Kavita (ebooks) work. Both run from the one system drive.
- **I have no backups yet.** The next section explains why.

Next up: a healthy disk, the first real backup, then hardening and a photo library.

## Why I tested the hard drive first

The 3 TB drive was meant to hold my backups. SMART said it was fine, but the raw numbers showed sectors the disk could not read, so I ran a full write and read test on it. It failed twice at the same spot, about three quarters of the way through. The full details are in the [build story](docs/build-story.md#5-the-old-disk-is-bad).

That sucks, because it means I have no backup disk and everything sits on one drive. But I'm glad I found out this way. If I had skipped the test, I would have copied my backups onto a dying disk and felt safe, and I would have learned the truth on the day I needed to restore. A backup on a bad disk is worse than no backup, because you think you have one. Check the disk before it holds the only copy of anything.

## More to read

- [Build story](docs/build-story.md): from a PC with no picture to a working server.
- [Security model](docs/security.md): what the AI can touch and what it can't.
- [Troubleshooting log](docs/troubleshooting.md): what broke and how I found it.

## Hardware

ASUS PRIME Z390-P, Intel i7-9700K, 16 GB RAM and a 1 TB NVMe drive that holds everything. The GTX 1660 Super is out because it failed, so the processor's built-in graphics does the video conversion. A 3 TB hard disk is installed, but it failed its tests and I don't use it.

## The scripts

I'm including the scripts because they are the real work, and the tests show how I checked them. They are written for my machine, so read them and change what you need.

| Path | What it does |
|---|---|
| `scripts/10-base.sh` | Creates the limited users and installs the software |
| `scripts/20-vault-sync.sh` | Notes sync and file permissions |
| `scripts/report/` | Phone alerts and the morning report |
| `scripts/night/` | The night job and its validator |
| `scripts/search/` | A one-time job that makes my wiki pages easier to find. The model gets no tools and only supplies words |
| `scripts/guard/` | Lets timed jobs start only at their set time |
| `scripts/backup/` | Disk health check, formatting, the full disk test and the nightly encrypted backup |
| `scripts/apps/` | Uptime Kuma and the heartbeats |
| `scripts/jellyfin/` | Media server, as a limited user, with read-only media |
| `scripts/media/` | Copies films from my PC to the server, continues after an interruption and deletes nothing |
| `scripts/kavita/` | Ebook library, as a limited user, with read-only books |

Before you run anything:

- `backup/02-disk.sh` and `backup/03-disk-test.sh` **erase a disk**. Both make you type `ERASE` first.
- You need Ubuntu 26.04, Docker, Tailscale, a Claude subscription and Obsidian Sync.
- The order I ran them in: `10-base.sh`, `20-vault-sync.sh`, `report/install.sh`, `night/install.sh` (it ends with a dry run), `night/enable.sh`, `apps/install.sh`, `apps/connect-monitors.sh`.

## Tests

The tests swap the system tools and Claude for fakes, so they never touch a real disk, network or account.

```bash
bash run-tests.sh
```

You need Bash and Node.js. I ran them with Git Bash on Windows and haven't run them on Linux yet.

## License

MIT, see [LICENSE](LICENSE). You can use and change the scripts, but they are written for my machine, so read them first.

## Built with Claude Code

Every script and test here was written with [Claude Code](https://claude.com/claude-code). I give it the goals, the rules, the limits and the end plan. Then we plan each part together before anything gets built. Claude writes and runs the code and checks its own work with tests and dry runs. After that I run each step on the server myself and tell it what happened. I make the decisions, and I type passwords and login codes myself, so Claude never sees them.

That is how every step went: plan together, build, check, run, write down what changed.
