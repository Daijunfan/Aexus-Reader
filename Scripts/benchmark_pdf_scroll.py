#!/usr/bin/env python3
"""Canonical 60-page multi-color PDF scroll & theme-switch benchmark.

Runs strict #15 prohibited-headless (isolated temp DB & Unix socket, zero focus
steal, zero pointer move) against any built or installed AexusMarginReader
binary so all agents measure the exact same workload on the exact same build.

Usage:
  python3 Scripts/benchmark_pdf_scroll.py \
      --app-bin "/Applications/Reader.app/Contents/MacOS/AexusMarginReader" \
      --out-json /tmp/pdf_scroll_bench.json \
      --out-png /tmp/pdf_scroll_dark_settled.png
"""
from __future__ import annotations

import argparse
import json
import math
import os
from pathlib import Path
import socket
import statistics
import subprocess
import sys
import tempfile
import time


DEFAULT_APP_BIN = "/Applications/Reader.app/Contents/MacOS/AexusMarginReader"


def generate_multicolor_pdf(path: Path, page_count: int = 60) -> Path:
    """Generate a deterministic 60-page multi-color PDF with text + colored figures."""
    objects: list[bytes] = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>",
    ]
    children: list[str] = []
    palette = [
        (0.85, 0.22, 0.20),  # crimson
        (0.16, 0.48, 0.88),  # cobalt
        (0.18, 0.66, 0.36),  # emerald
        (0.90, 0.58, 0.12),  # amber
        (0.56, 0.30, 0.82),  # violet
    ]
    for page in range(page_count):
        page_id = len(objects) + 1
        stream_id = page_id + 1
        children.append(f"{page_id} 0 R")
        objects.append(
            (
                f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
                f"/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> "
                f"/Contents {stream_id} 0 R >>"
            ).encode("ascii")
        )
        c1 = palette[page % len(palette)]
        c2 = palette[(page + 2) % len(palette)]
        c3 = palette[(page + 4) % len(palette)]
        lines: list[str] = [
            "q",
            f"{c1[0]:.2f} {c1[1]:.2f} {c1[2]:.2f} rg 54 736 504 10 re f",
            "0.95 0.96 0.99 rg 54 510 504 125 re f",
            f"{c2[0]:.2f} {c2[1]:.2f} {c2[2]:.2f} rg 72 532 130 82 re f",
            f"{c3[0]:.2f} {c3[1]:.2f} {c3[2]:.2f} rg 224 532 145 82 re f",
            f"{c1[0]:.2f} {c1[1]:.2f} {c1[2]:.2f} rg 390 532 148 82 re f",
            "0.12 0.14 0.18 RG 1.2 w 54 510 504 125 re S",
            "Q",
            "BT",
            "0.10 0.10 0.12 rg",
            f"/F2 18 Tf 54 700 Td (Chapter {(page // 6) + 1} - Page {page + 1} of {page_count}) Tj",
            "/F1 11 Tf 0 -28 Td (Deterministic 60-page multi-color PDF benchmark fixture for Light vs Dark scrolling.) Tj",
            "0 -18 Td (Preserved color charts above verify linear-sRGB CIHueAdjust fidelity after settle.) Tj",
        ]
        y = 480
        for row in range(18):
            lines.append(
                f"1 0 0 1 54 {y} Tm /F1 10.5 Tf "
                f"(Row {row + 1:02d} P{page + 1:02d}: Smooth 120Hz scrolling requires zero main-thread bitmap stalls across cold and warm pages.) Tj"
            )
            y -= 22
        lines.append("ET")
        stream = ("\n".join(lines) + "\n").encode("ascii")
        objects.append(b"<< /Length " + str(len(stream)).encode("ascii") + b" >>\nstream\n" + stream + b"endstream")

    objects[1] = f"<< /Type /Pages /Count {page_count} /Kids [{' '.join(children)}] >>".encode("ascii")
    data = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for index, payload in enumerate(objects, 1):
        offsets.append(len(data))
        data.extend(f"{index} 0 obj\n".encode("ascii") + payload + b"\nendobj\n")
    startxref = len(data)
    data.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for offset in offsets[1:]:
        data.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    data.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{startxref}\n%%EOF\n".encode("ascii")
    )
    path.write_bytes(bytes(data))
    return path


def send_ipc(sock_path: Path, payload: dict, timeout: float = 15.0) -> tuple[dict, float]:
    t0 = time.perf_counter()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.settimeout(timeout)
        conn.connect(str(sock_path))
        conn.sendall(json.dumps(payload).encode("utf-8") + b"\n")
        chunks = bytearray()
        while True:
            chunk = conn.recv(65536)
            if not chunk:
                break
            chunks.extend(chunk)
            if b"\n" in chunk:
                break
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return json.loads(chunks.decode("utf-8").splitlines()[0]), elapsed_ms


def run_cli(app_bin: Path, env: dict[str, str], args: list[str]) -> tuple[dict, float]:
    cli_env = env.copy()
    cli_env["AEXUS_MARGIN_CLI"] = "1"
    t0 = time.perf_counter()
    proc = subprocess.run(
        [str(app_bin)] + args,
        env=cli_env,
        capture_output=True,
        text=True,
        check=False,
    )
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    if proc.returncode != 0:
        raise RuntimeError(f"CLI failed ({proc.returncode}) for {args}: {proc.stderr or proc.stdout}")
    out = proc.stdout.strip()
    try:
        return json.loads(out), elapsed_ms
    except json.JSONDecodeError:
        return {"raw": out}, elapsed_ms


def summarize(samples_ms: list[float]) -> dict[str, float]:
    ordered = sorted(samples_ms)
    n = len(ordered)
    p95_idx = min(n - 1, max(0, math.ceil(0.95 * n) - 1))
    return {
        "count": n,
        "p50_ms": round(statistics.median(ordered), 2),
        "p95_ms": round(ordered[p95_idx], 2),
        "max_ms": round(ordered[-1], 2),
        "mean_ms": round(statistics.mean(ordered), 2),
    }


def wait_for_socket(sock_path: Path, proc: subprocess.Popen, timeout: float = 20.0) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(f"App exited early with code {proc.returncode}")
        if sock_path.exists():
            try:
                resp, _ = send_ipc(sock_path, {"id": "ready", "action": "status"}, timeout=2.0)
                if resp.get("ok"):
                    return
            except (OSError, ValueError):
                pass
        time.sleep(0.1)
    raise RuntimeError("Timed out waiting for prohibited-headless IPC socket")


def run_scroll_suite(
    sock_path: Path,
    app_bin: Path,
    env: dict[str, str],
    mode: str,
    delta_steps: int,
    jump_pages: list[int],
    via_cli: bool,
) -> dict:
    """Measure delta scroll + page jumps using either direct IPC or `app scroll` CLI."""
    def invoke_scroll(delta: int | None = None, page: int | None = None) -> float:
        if via_cli:
            if delta is not None:
                _, ms = run_cli(app_bin, env, ["app", "scroll", "--delta", str(delta), "--json"])
                return ms
            _, ms = run_cli(app_bin, env, ["app", "scroll", "--page", str(page), "--json"])
            return ms
        args = {"deltaY": str(delta)} if delta is not None else {"page": str(page)}
        resp, ms = send_ipc(sock_path, {"id": f"scr-{mode}", "action": "setPresentation", "liveCommand": "scroll", "liveArgs": args})
        if not resp.get("ok"):
            raise RuntimeError(f"scroll failed: {resp}")
        return ms

    # Reset to page 0 before delta scroll
    invoke_scroll(page=0)
    time.sleep(0.05)

    delta_ms: list[float] = []
    for _ in range(delta_steps):
        delta_ms.append(invoke_scroll(delta=420))

    page_ms: list[float] = []
    for p in jump_pages:
        page_ms.append(invoke_scroll(page=p))

    return {
        "delta": summarize(delta_ms),
        "page_jump": summarize(page_ms),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app-bin", type=Path, default=Path(DEFAULT_APP_BIN))
    parser.add_argument("--pages", type=int, default=60)
    parser.add_argument("--steps", type=int, default=15)
    parser.add_argument("--via-cli", action="store_true", help="Measure end-to-end `aexus-margin app scroll` CLI latency (includes process spawn)")
    parser.add_argument("--out-json", type=Path, default=None)
    parser.add_argument("--out-png", type=Path, default=None)
    args = parser.parse_args()

    app_bin = args.app_bin.resolve()
    if not app_bin.exists():
        print(f"ERROR: app binary not found at {app_bin}", file=sys.stderr)
        return 2

    with tempfile.TemporaryDirectory(prefix="aexus_pdf_scroll_bench_") as tmp:
        root = Path(tmp)
        pdf_path = generate_multicolor_pdf(root / "bench_60p_multicolor.pdf", page_count=args.pages)
        db_path = root / "bench.sqlite"
        sock_path = root / "bench.sock"

        env = os.environ.copy()
        env.pop("AEXUS_MARGIN_CLI", None)
        env["AEXUS_HEADLESS_TEST"] = "1"
        env["AEXUS_MARGIN_DB"] = str(db_path)
        env["AEXUS_MARGIN_SOCK"] = str(sock_path)

        # Import 60-page PDF via CLI before launching GUI
        imp, _ = run_cli(app_bin, env, ["doc", "import", str(pdf_path), "--json"])
        doc_id = imp.get("document", {}).get("id") or imp.get("id") or imp.get("data", {}).get("id")
        if not doc_id:
            docs, _ = run_cli(app_bin, env, ["doc", "list", "--json"])
            items = docs if isinstance(docs, list) else docs.get("documents", [])
            doc_id = items[0]["id"]

        log_file = (root / "app.log").open("wb")
        proc = subprocess.Popen(
            [str(app_bin), "--headless"],
            env=env,
            stdout=log_file,
            stderr=subprocess.STDOUT,
        )
        try:
            wait_for_socket(sock_path, proc)
            # Open document in reader and ensure lightWhite baseline
            resp, _ = send_ipc(sock_path, {"id": "open", "action": "openDocument", "documentID": doc_id, "pageIndex": 0})
            if not resp.get("ok"):
                raise RuntimeError(f"open failed: {resp}")
            time.sleep(0.4)

            def set_theme(theme_name: str) -> float:
                r, ms = send_ipc(sock_path, {"id": f"theme-{theme_name}", "action": "setTheme", "theme": theme_name})
                if not r.get("ok"):
                    raise RuntimeError(f"theme {theme_name} failed: {r}")
                return ms

            set_theme("lightWhite")
            time.sleep(0.2)

            jump_pages_cold = [3, 7, 12, 18, 24, 30, 35, 41, 47, 52, 56, 59, 44, 22, 10][: args.steps]
            jump_pages_warm = jump_pages_cold

            # Light Cold & Warm
            light_cold = run_scroll_suite(sock_path, app_bin, env, "light_cold", args.steps, jump_pages_cold, args.via_cli)
            light_warm = run_scroll_suite(sock_path, app_bin, env, "light_warm", args.steps, jump_pages_warm, args.via_cli)

            # Theme switches (measuring the exact darkBlack spike!)
            theme_switches = {}
            for target in ["darkBlack", "warmParchment", "eyeCareGreen", "lightWhite", "darkBlack"]:
                key = f"to_{target}" if f"to_{target}" not in theme_switches else f"to_{target}_warm"
                theme_switches[key] = round(set_theme(target), 2)
                time.sleep(0.15)

            # Dark Cold & Warm (now in darkBlack)
            dark_cold = run_scroll_suite(sock_path, app_bin, env, "dark_cold", args.steps, jump_pages_cold, args.via_cli)
            dark_warm = run_scroll_suite(sock_path, app_bin, env, "dark_warm", args.steps, jump_pages_warm, args.via_cli)

            # Capture settled dark PNG after 250ms settle
            png_info = None
            if args.out_png:
                args.out_png.parent.mkdir(parents=True, exist_ok=True)
                send_ipc(sock_path, {"id": "p5", "action": "setPresentation", "liveCommand": "scroll", "liveArgs": {"page": "5"}})
                time.sleep(0.30)
                shot_resp, shot_ms = send_ipc(
                    sock_path,
                    {"id": "shot", "action": "setPresentation", "liveCommand": "screenshot", "liveArgs": {"outputPath": str(args.out_png)}},
                )
                png_info = {"path": str(args.out_png), "ok": shot_resp.get("ok"), "ms": round(shot_ms, 2)}

            report = {
                "app_bin": str(app_bin),
                "pages": args.pages,
                "steps": args.steps,
                "transport": "cli" if args.via_cli else "ipc",
                "theme_switch_ms": theme_switches,
                "light_cold": light_cold,
                "light_warm": light_warm,
                "dark_cold": dark_cold,
                "dark_warm": dark_warm,
                "ratios": {
                    "cold_delta_dark_vs_light": round(dark_cold["delta"]["p50_ms"] / max(0.01, light_cold["delta"]["p50_ms"]), 2),
                    "warm_delta_dark_vs_light": round(dark_warm["delta"]["p50_ms"] / max(0.01, light_warm["delta"]["p50_ms"]), 2),
                    "cold_page_dark_vs_light": round(dark_cold["page_jump"]["p50_ms"] / max(0.01, light_cold["page_jump"]["p50_ms"]), 2),
                    "warm_page_dark_vs_light": round(dark_warm["page_jump"]["p50_ms"] / max(0.01, light_warm["page_jump"]["p50_ms"]), 2),
                },
                "settled_dark_png": png_info,
            }
            text = json.dumps(report, indent=2)
            if args.out_json:
                args.out_json.parent.mkdir(parents=True, exist_ok=True)
                args.out_json.write_text(text + "\n", encoding="utf-8")
            print(text)
            return 0
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3)
            log_file.close()


if __name__ == "__main__":
    raise SystemExit(main())
