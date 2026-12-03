# Demo runbook: Brenden's segment, Mon Dec 7 (KAN-70), updated Dec 3 (new repo layout: every command runs from the repo root)

Our slot is 2:58–3:18 PM in SITE 2061 (setup from 2:57). Wait in SITE 2022 until Incendicool starts at 2:37; the next group may be in 2061 while they present, so that's when to go in and set up quietly.
Per the prof (Dec 2 class): a short system view first, then each member demos their own part live (about 4 minutes each), then a 1-minute wrap. Yours is about 4 minutes. Video only as a backup, with the reason said out loud.

## The night before
- [ ] `cd ~/CEGCapstone && git checkout main && git pull`, activate your venv (the same one as before, e.g. `source vhdl-sim/.venv/bin/activate`), `unset PYTHONPATH`
- [ ] `bash testbenches/scripts/check_laptop.sh`: every line OK (30 s)
- [ ] `bash run_all_tests.sh --full-size`: 20 of 20 PASS (24 min on Dec 3, proof `proofs/2026-12-03_1422`; needs about 6.5 GB free). Without the memory: `bash run_all_tests.sh`, 19 of 19 (about 16 minutes), and show the Dec 3 proof for the full size. Steps 5-7 of the demo show this run's proof and times.
- [ ] `bash misc/demo/brenden_demo.sh --no-pause`: rehearsal, about 1 minute without pauses (58 s on Dec 2). Then once with pauses, timed: about 5 minutes.
- [ ] GTKWave opens from WSL (WSLg): `gtkwave sim_build/demo_wave/request_path.ghw testbenches/vhdl/waves/demo_wave.gtkw &`
- [ ] Browser tabs ready: `misc/demo/visualizer/shuffle.html` (the group opening), `proofs/<date>/SUMMARY.html`.
- [ ] Backup on the desktop: `AMTD_demo_reel.mp4` and `AMTD_shuffle_animation.mp4`.
- [ ] Charge the laptop and pack the charger. Terminal font large (Ctrl + = a few times).

## In the room (60-second setup)
1. Terminal open in `~/CEGCapstone`, venv active, `bash misc/demo/brenden_demo.sh` typed but not run.
2. Browser with the shuffle animation and the proof page in the background.
3. If the projector or WSL misbehaves, say why and play the backup video. Don't debug live.

## What to say (about 5 minutes): `bash misc/demo/brenden_demo.sh`

Live = runs in the room. Pre-run = too long to run live, shown from last night's proof folder with each run's time.

| Time | Step on screen | Live? (time on Dec 2) | Say |
|---|---|---|---|
| 0:00 | GO: whole-system test starts in the background | Live (57 s) | "I'll start the whole system first. That's all four of our parts in one simulation, and a scoreboard checks every read." |
| 0:20 | 1/7: 4 planted bugs, each one line | Live (22 s) | "How do I know my tests work? A test that has never failed proves nothing. Here are four realistic one-line bugs, put into a copy of my code one at a time. Each is caught, and it names the test that caught it." |
| 1:00 | 2/7: the real files pass | Live (25 s) | "Same tests on my real files: they pass." |
| 1:35 | 3/7: GTKWave | Live (1 s) | "Line 0x1234 uses the old key, physical line 0x02C9. The churn sets its Mov flag, and in that same cycle the address goes to 0x0C91, the new key's place. Line 0x1235 hasn't moved, so it stays on the old key." |
| 2:15 | 4/7: whole system done | Live | "100,338 reads and writes during the churn, 0 wrong, and every block reads back right afterwards. At full size, 524,288 blocks and 170,151 accesses, also 0 wrong: that takes 7 minutes, so it's in the proof." |
| 2:50 | 5/7: must-fail runs | Pre-run (58, 88, 102, 109 s) | "Same test, built wrong on purpose. Our first churn engine lost 18,128 blocks, so we use Ben's structural engine. Our new diagram, built exactly as drawn, fails twice: without the RAM's read strobe 1,999 of 2,000 reads are wrong, and forwarding buffered data instead of holding the program loses 18,164 blocks. And a Flag Table that isn't write-first loses 18,259." |
| 3:40 | 6/7: all 24 planted bugs | Pre-run (108 s) | "All 24, including five in the new engine-to-Flag-Table bridge. One slipped through the first time, which showed me a weak reset test, so I fixed the test." |
| 4:20 | 7/7: proof page | Pre-run | "Every run with its time, log and waveform, on this laptop last night. Next term the same tests run on the FPGA. What I learned: test before you build, plan around the parts you depend on, and prove your tests can fail." |

## Part 1 (whole group, about 1.5 minutes): the shuffle animation
Open `misc/demo/visualizer/shuffle.html` full screen (F). Scenes 1, 2 and 4 (keys 1, 2, 4) show the whole system end to end:
no defence and the victim flips at 1,000 reads; a secret key moves the attacker's rows away; repeated churns and no
row ever flips. Michael can use scene 3 (Mov and Buff routing every read during a churn) for his own part.
`bash misc/demo/live_demo.sh` still works if the group wants the real whole-system run and its replay instead.

## Backups and proof
- **Backup videos, only if a laptop fails:** `AMTD_shuffle_animation.mp4` (80 s) and `misc/demo/reel/AMTD_demo_reel.mp4`
  (85 s, real runs). The prof prefers live and asked for a reason if we use a video, so say it out loud.
  Play them in VLC with Loop on, or with `misc/demo/reel/player.html`.
- **Proof that everything passes:** the night before, run `bash run_all_tests.sh` and keep
  `proofs/<date_time>/SUMMARY.html` open in a browser tab. If someone asks "did you really run it", show that page
  and open one waveform from `proofs/<date_time>/waves/` in GTKWave. The laptop screenshot of the 12-of-12 quick run
  is in `proofs/screenshots/`.
- **Laptop check:** `bash testbenches/scripts/check_laptop.sh` on every laptop that will be used (30 s). It says which parts will run.

## Likely questions
- **Why Python tests for VHDL?** cocotb lets us write the golden model, random tests and the Rowhammer model in Python, while the hardware stays the exact VHDL we synthesise.
- **How do you know the tests are any good?** 24 realistic one-line bugs planted on purpose, 24 caught (`results/planted_bugs.md`); one slipped through first, so RAM-01 was strengthened. Plus four system runs that must fail.
- **Can FPGA memory be Rowhammered?** No. Block RAM is SRAM, so flips are emulated by a disturbance model; next term it moves into VHDL on the board.
- **What did the tests find?** Ben's first engine lost writes mid-move; the Dec 2 diagram fails twice as drawn (RAM read strobe, Buff forwarding); the address had to be re-cut to fit the 19-bit RAM; flags must be per block; KeyGen needed edge detection; the Epoch trick needs every flag written, fixed points included; and (Dec 3) Ben's engine and the Flag Table needed a bridge (physical to logical flags, the engine's status inputs), with the table write-first or program writes are lost (7,291 wrong reads without it).
- **Full test guide:** the doc "AMTD: my components, their tests, and the demo" has every test in plain words and more questions.
