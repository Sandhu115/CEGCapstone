#!/usr/bin/env python3
"""
make_reel.py -- film the looping demo reel (AMTD_demo_reel.mp4) from real runs.

Scenes: title card -> terminal (whole-system test) -> churn replay -> terminal (attack)
-> attack replay -> summary card. Terminal scenes replay the real terminal output of
testbenches/scripts/run_system.sh --trace and misc/demo/attack_demo.sh (time compressed, which the caption says);
the replay scenes film visualizer/churn.html and visualizer/index.html frame by frame from
the traces those runs wrote.

Needs: playwright (Chromium) and ffmpeg. Usage, from the repo root after running both scripts (paths below: python3 misc/demo/reel/make_reel.py ...):
    python3 reel/make_reel.py --system-out system_out.txt --attack-out attack_out.txt
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

from playwright.sync_api import sync_playwright

HERE = Path(__file__).resolve().parent
SIM = HERE.parent
FPS = 30
VIEW = {"width": 1600, "height": 900}
SCALE = 1.2                                  # 1600 x 900 CSS px -> 1920 x 1080 video
ENC = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-r", str(FPS)]
CHROME = os.environ.get("CHROME", "/usr/bin/google-chrome")

CAPTION_CSS = """
#reelcap{position:fixed;left:24px;right:24px;bottom:18px;z-index:99;padding:14px 20px;border-left:4px solid #ff8fa3;
 background:rgba(36,22,43,.96);border-radius:6px;font:19px/1.4 Inter,"Segoe UI",system-ui,sans-serif;color:#f6eef8;
 box-shadow:0 6px 24px rgba(0,0,0,.45)}
#reelcap .step{font:600 13px Inter,system-ui,sans-serif;letter-spacing:.08em;color:#ff8fa3;margin-bottom:4px;text-transform:uppercase}
#reelcap b{color:#ffe9a8;font-weight:600}
"""


def clean(line):
    line = re.sub(r"\x1b\[[0-9;]*m", "", line).rstrip()
    return re.sub(r"^.*\(report (note|error)\): ", "", line)


def encode_frames(out, width_height=None):
    """Start an ffmpeg that takes JPEG frames on stdin and writes one scene file."""
    tmp = str(out) + ".part.mp4"
    p = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "image2pipe", "-framerate", str(FPS),
                          "-c:v", "mjpeg", "-i", "-", "-vf", f"scale=1920:1080,format=yuv420p", *ENC, tmp],
                         stdin=subprocess.PIPE)
    return p, tmp


def finish(p, tmp, out):
    p.stdin.close()
    if p.wait() != 0:
        sys.exit(f"ffmpeg failed for {out}")
    os.replace(tmp, out)


def still(page, out, seconds):
    jpg = str(out) + ".jpg"
    page.screenshot(path=jpg, type="jpeg", quality=92)
    tmp = str(out) + ".part.mp4"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-framerate", str(FPS), "-i", jpg, "-vf",
                    f"scale=1920:1080,format=yuv420p,loop=-1:1,trim=duration={seconds},"
                    f"fade=in:st=0:d=0.4,fade=out:st={seconds - 0.4}:d=0.4", *ENC, tmp], check=True)
    os.replace(tmp, out)
    os.remove(jpg)


def film(page, out, seconds, step_js, fade=True):
    """Call step_js(t) for every frame time t, screenshot, and pipe into one scene file."""
    n = int(round(seconds * FPS))
    p, tmp = encode_frames(out)
    for i in range(n):
        t = i / FPS
        page.evaluate(step_js, t)
        page.evaluate("() => new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))")
        p.stdin.write(page.screenshot(type="jpeg", quality=92))
    finish(p, tmp, out)
    if fade:   # fade inside the same file (re-encode this one scene only)
        tmp2 = str(out) + ".fade.mp4"
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(out), "-vf",
                        f"fade=in:st=0:d=0.4,fade=out:st={seconds - 0.4}:d=0.4", *ENC, tmp2], check=True)
        os.replace(tmp2, out)


def terminal_lines(text, keep, times, cls):
    """Pick the lines worth showing and give each a compressed timestamp."""
    lines = [clean(l) for l in text.splitlines()]
    lines = [l for l in lines if l and any(re.search(k, l) for k in keep)]
    out = []
    for l in lines:
        t = next((v for k, v in times if re.search(k, l)), None)
        c = next((v for k, v in cls if re.search(k, l)), "")
        out.append([t, l, c])
    # fill missing times by interpolation
    last = 1.4
    for i, row in enumerate(out):
        if row[0] is None:
            row[0] = last + 0.25
        last = row[0]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--system-out", required=True)
    ap.add_argument("--attack-out", required=True)
    ap.add_argument("--out", default=str(SIM / "reel" / "AMTD_demo_reel.mp4"))
    ap.add_argument("--recorded", default="")
    a = ap.parse_args()

    churn = (SIM / "visualizer" / "churn_trace.js").read_text()
    m = json.loads(churn[churn.index("{"):churn.rindex("}") + 1])
    S = m["summary"]
    blocks = m["rows"] * m["blocksPerRow"]
    recorded = a.recorded or m["made"]

    sys_lines = terminal_lines(Path(a.system_out).read_text(),
        keep=[r"^== AMTD", r"^AMTD system test", r"^Initial key", r"^DI-01", r"^CE-0", r"^Keys after", r"^SYSTEM", r"took \d+ s", r"churn replay data"],
        times=[(r"^== AMTD", 1.6), (r"^AMTD system test", 2.2), (r"^Initial key", 2.8), (r"^DI-01", 5.5), (r"^CE-02", 11.5),
               (r"^CE-05", 11.9), (r"^CE-04", 12.3), (r"^Keys after", 12.7), (r"^CE-03", 15.5), (r"^SYSTEM", 16.4),
               (r"took \d+ s", 16.8), (r"churn replay data", 17.1)],
        cls=[(r"SYSTEM PASS", "ok"), (r"SYSTEM FAIL|MISMATCH", "bad"), (r"^== ", "b"), (r"mismatches = 0", "hi"), (r"took", "m")])
    atk_text = Path(a.attack_out).read_text()
    atk_lines = terminal_lines(atk_text,
        keep=[r"^== ", r"passed", r"took", r"C0 no AMTD", r"C1 fixed key", r"C2 churn every", r"^\s*(No AMTD|Churn:)", r"Configuration"],
        times=[(r"^== 1", 1.5), (r"passed", 5.5), (r"took", 5.8), (r"^== 2", 6.4), (r"Configuration", 6.8), (r"C0 no AMTD", 7.1),
               (r"C1 fixed key", 7.4), (r"C2 churn every 1,900", 7.7), (r"C2 churn every 2,100", 8.0), (r"No AMTD", 8.6), (r"Churn:", 8.9)],
        cls=[(r"^== ", "b"), (r"passed", "ok"), (r"C0 no AMTD|YES at", "bad"), (r"C2 churn every 1,900", "ok"), (r"took", "m")])

    work = Path(tempfile.mkdtemp(prefix="reel_"))
    scenes = []
    with sync_playwright() as pw:
        br = pw.chromium.launch(executable_path=CHROME, args=["--allow-file-access-from-files"])
        page = br.new_page(viewport=VIEW, device_scale_factor=SCALE)

        # 1. title
        page.goto((HERE / "card.html").as_uri())
        page.evaluate("c => setup(c)", {
            "kicker": "CEG 4912 · Group 3 · AMTD Memory Controller",
            "title": "The whole controller, simulated",
            "sub": "Every block the team built, running together in GHDL, then a Rowhammer attack with and without AMTD.",
            "parts": [["KeyGen · KeyStorage · RAM", "Brenden"], ["Beneš network × 7", "Ben, with Michael's 2×2 switch"],
                      ["Churn Engine", "Ben"], ["Arbiter", "Satveer"], ["Flag Table", "behavioural model"], ["Tests + replays", "Brenden"]],
            "foot": f"Recorded from real simulation runs, {recorded}. Terminal output is replayed faster than real time."})
        scenes.append(work / "s1.mp4"); still(page, scenes[-1], 6)

        # 2. terminal: whole system
        page.goto((HERE / "term.html").as_uri())
        page.evaluate("sc => setup(sc)", {
            "step": "Step 1 of 4 · The whole system in one simulation",
            "caption": f"The program writes all <b>{blocks:,}</b> blocks. Ben's <b>Churn Engine</b> then moves every block to its new place through Satveer's <b>Arbiter</b> while the program keeps reading and writing. A scoreboard checks every read; then every block is read back. <span style='color:#cdbdd6'>(Real run: about 1 minute.)</span>",
            "prompt": "$", "command": "bash system/run_system.sh --trace", "typeSeconds": 1.2, "lines": sys_lines})
        scenes.append(work / "s2.mp4"); film(page, scenes[-1], 20.5, "t => renderAt(t)")

        # 3. churn replay
        page.goto((SIM / "visualizer" / "churn.html").as_uri())
        page.add_style_tag(content=CAPTION_CSS + "header.band{display:none}main.band{padding-top:14px!important}main+section,main+section+section{display:none}.say{min-height:0}.panel .cap{display:none}")
        page.evaluate("""cap => {const d=document.createElement('div');d.id='reelcap';d.innerHTML=cap;document.body.append(d)}""",
            f"<div class='step'>Step 2 of 4 · Replay of that churn</div>Each square is one memory row; it lights up when its data reaches its new-key place. The engine follows the permutation's cycles, so the map fills in a scattered pattern. The program ran alongside: <b>{S['reads'] + S['writes']:,} accesses, {S['wrongReads']} wrong reads</b>.")
        tmax = S["churnCycles"]
        film(page, work / "s3.mp4", 22,
             f"""t => {{const s=document.getElementById('scrub');const v=Math.min({tmax},Math.round(t/19*{tmax}));
                  s.value=String(v);s.dispatchEvent(new Event('input'));}}""")
        scenes.append(work / "s3.mp4")

        # 4. terminal: attack
        page.goto((HERE / "term.html").as_uri())
        page.evaluate("sc => setup(sc)", {
            "step": "Step 3 of 4 · A Rowhammer attack",
            "caption": "The attacker reads the two memory rows beside a victim thousands of times. Every address goes through our VHDL (KeyGen, KeyStorage, Flag Table, Ben's Beneš networks, Mux); a model counts how much each row is disturbed. A row that reaches the threshold flips a bit.",
            "prompt": "$", "command": "bash attack_demo.sh", "typeSeconds": 0.9, "lines": atk_lines})
        scenes.append(work / "s4.mp4"); film(page, scenes[-1], 12, "t => renderAt(t)")

        # 5. attack replay
        page.goto((SIM / "visualizer" / "index.html").as_uri())
        page.add_style_tag(content=CAPTION_CSS + "header.band{display:none}main.band{padding-top:10px!important}main~section{display:none}.say{min-height:3.2em!important;font-size:14px}.pg{gap:10px!important}.strips .cap{display:none}")
        page.evaluate("""cap => {const d=document.createElement('div');d.id='reelcap';d.innerHTML=cap;document.body.append(d)}""",
            "<div class='step'>Step 4 of 4 · Left: no AMTD · Right: AMTD, new key every 1,900 accesses</div>Without AMTD the victim's row reaches the flip threshold at access <b>1,000</b> and its data is corrupted. With churn, every new key moves the blocks, the built-up disturbance stays behind, and <b>no row ever reaches the threshold</b>.")
        film(page, work / "s5.mp4", 17,
             """t => {const s=document.getElementById('scrub');const v=Math.min(6000,Math.round(t/14.5*6000));
                  s.value=String(v);s.dispatchEvent(new Event('input'));}""")
        scenes.append(work / "s5.mp4")

        # 6. summary
        page.goto((HERE / "card.html").as_uri())
        page.evaluate("c => setup(c)", {
            "kicker": "What the simulation showed",
            "title": "Data stays correct. Attacks stop.",
            "sub": "All in simulation (GHDL 4.1). The FPGA prototype and the activation tracker are next term.",
            "cells": [[f"{S['wrongReads']}", f"wrong reads during a full churn ({S['reads'] + S['writes']:,} program accesses)"],
                      [f"{blocks:,}", "blocks read back correctly after the churn"],
                      ["1,000", "attacker reads until the victim flips without AMTD", "r"],
                      ["0", "rows flipped with a new key every 1,900 accesses"]],
            "foot": f"Churn: {S['churnCycles']:,} clock cycles ({S['churnCycles'] / 1e5:.1f} ms at 100 MHz). Full size (524,288 blocks) also passes. Reel loops."})
        scenes.append(work / "s6.mp4"); still(page, scenes[-1], 8)
        br.close()

    lst = work / "list.txt"
    lst.write_text("".join(f"file '{s}'\n" for s in scenes))
    tmp = a.out + ".part.mp4"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", str(lst), "-c", "copy",
                    "-movflags", "+faststart", tmp], check=True)
    os.replace(tmp, a.out)
    shutil.rmtree(work)
    print("wrote", a.out)


if __name__ == "__main__":
    main()
