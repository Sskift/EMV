"""Replay one control read behind one simulated observation in SKFIY-NEXT's stdio FIFO."""
import argparse
from contextlib import ExitStack, contextmanager
import csv
import json
import math
from pathlib import Path
import runpy
import signal
from statistics import median
import subprocess
import sys
from time import perf_counter_ns, sleep

base = runpy.run_path(str(Path(__file__).resolve().with_name("transport.py")))
encode, require = base["encode"], base["require"]
TARGET = base["expected_state"]("EMV-160")
BACKGROUND = base["expected_state"]("EMV-000")
DELAYS = (48, 145, 205)
MODES = ("single", "fifo", "cancel", "finish", "parallel")
FIELDS = ("turn", "observation_ms", "mode", "admit_to_submit_ns", "submit_to_reply_ns",
          "admit_to_both_ns", "completed", "cancelled")
REPEATS = 10


@contextmanager
def server(path):
    require(path.resolve(strict=True).name == "fixture", "pass the isolated test executable")
    env = {"PATH": "/usr/bin:/bin", "HOME": str(path.parent), "TMPDIR": str(path.parent)}
    with subprocess.Popen([str(path)], cwd=path.parent, env=env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE) as child:
        try:
            hello, _ = base["roundtrip"](child, {
                "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
                    "capabilities": {}, "protocolVersion": "2025-11-25",
                    "clientInfo": {"name": "queue-fixture", "version": "1"}}})
            require(hello["serverInfo"]["version"] == "0.10.6", "version mismatch")
            child.stdin.write(encode({"jsonrpc": "2.0", "method": "notifications/initialized"}))
            for n in range(2, 14):
                payload, _ = base["roundtrip"](child, request(n, "EMV-160"))
                require(payload == TARGET, "warmup mismatch")
            yield child
            child.stdin.close()
            require(child.wait(timeout=5) == 0, "fixture failed")
            require(child.stdout.read() == child.stderr.read() == b"", "unconsumed responses")
        finally:
            if child.poll() is None:
                child.kill()


def request(key, name, **options):
    return {"jsonrpc": "2.0", "id": key, "method": "tools/call",
            "params": {"name": "get_app_state", "arguments": {
                "app": name, "ocr": False, "screenshot": False, **options}}}


def receive(child, key):
    data = json.loads(child.stdout.readline())
    require(data.get("id") == key and data.get("jsonrpc") == "2.0"
            and "error" not in data, "unexpected outcome")
    return data["result"]


def schedule():
    for turn in range(REPEATS):
        for j in range(len(DELAYS)):
            delay = DELAYS[(turn+j) % len(DELAYS)]
            for i in range(len(MODES)):
                yield turn, delay, MODES[(turn+j+i) % len(MODES)]


def run_trial(pipes, index, turn, delay, mode):
    # Rotate which process gets the foreground query as well as the mode order.
    a, b = pipes[::1 if index % 2 else -1]
    source = b if mode == "parallel" else a
    busy = mode != "single"
    cancel = mode in ("cancel", "finish")
    key = 5000 + index * 2
    prior = None
    if busy:
        source.stdin.write(encode(request(key, "EMV-000", fixture_ms=delay,
                                          fixture_cancellable=mode != "finish")))
        source.stdin.flush()
        require(source.stderr.readline() == b"reading\n", "read did not start")
    admitted = perf_counter_ns()
    if busy:
        sleep(0.010)  # The final intent arrives during an earlier, speculative read.
    now = perf_counter_ns()
    if cancel:
        a.stdin.write(encode({"jsonrpc": "2.0", "method": "notifications/cancelled",
                              "params": {"requestId": key}}))
    a.stdin.write(encode(request(key+1, "EMV-160")))
    a.stdin.flush()
    if mode == "fifo":
        prior = receive(a, key)
    reply = receive(a, key+1)
    got = perf_counter_ns()
    if mode == "parallel":
        prior = receive(b, key)
    flag = source.stderr.readline() if busy else b""
    end = perf_counter_ns()
    require(reply == TARGET, "bad foreground result")
    require(prior == (BACKGROUND if busy and not cancel else None), "bad background result")
    require(flag == (b"cancelled\n" if cancel else b"done\n" if busy else b""), "completion marker")
    return dict(zip(FIELDS, (turn, delay, mode, now - admitted, got - now, end - admitted,
                             int(prior is not None), int(cancel))))


def run(binary):
    signal.signal(signal.SIGALRM, base["timeout"])
    signal.alarm(75)
    try:
        with ExitStack() as stack:
            pipes = [stack.enter_context(server(binary)) for _ in range(2)]
            return [run_trial(pipes, i, *item) for i, item in enumerate(schedule())]
    finally:
        signal.alarm(0)


def verify(rows):
    order = list(schedule())
    require(len(rows) == len(order), "incomplete schedule")
    for i, (row, item) in enumerate(zip(rows, order)):
        require(tuple(row) == FIELDS and all(str(row[k]).isdecimal() for k in FIELDS if k != "mode"),
                f"bad columns {i}")
        turn, delay, mode = item
        require((int(row["turn"]), int(row["observation_ms"]), row["mode"]) == item,
                f"wrong assignment {i}")
        lead, latency, end, done, cancelled = (int(row[k]) for k in FIELDS[3:])
        require(0 < latency <= end - lead and end < 10**10, f"bad timing {i}")
        require(mode == "single" or lead >= 9_000_000, f"too little lead {i}")
        require(done == int(mode in ("fifo", "parallel")) and cancelled == int(mode in ("cancel", "finish")),
                f"bad receipts {i}")


def report(rows):
    verify(rows)
    for delay in DELAYS:
        for mode in MODES:
            selected = [row for row in rows if row["mode"] == mode and int(row["observation_ms"]) == delay]
            xs = sorted(int(r["submit_to_reply_ns"]) / 1e6 for r in selected)
            print(delay, mode, len(xs), "P50/P95", round(median(xs), 3),
                  round(xs[math.ceil(.95*len(xs))-1], 3), "ms", "both done P50",
                  round(median(int(r["admit_to_both_ns"])/1e6 for r in selected), 3))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    source = p.add_mutually_exclusive_group(required=True)
    source.add_argument("--fixture", type=Path)
    source.add_argument("--summary", type=Path)
    p.add_argument("--raw", action="store_true")
    opts = p.parse_args()
    if opts.fixture:
        records = run(opts.fixture)
    else:
        with opts.summary.open(newline="") as f:
            records = list(csv.DictReader(f))
    if opts.raw:
        verify(records)
        writer = csv.DictWriter(sys.stdout, fieldnames=FIELDS, lineterminator="\n")
        writer.writeheader()
        writer.writerows(records)
    else:
        report(records)
