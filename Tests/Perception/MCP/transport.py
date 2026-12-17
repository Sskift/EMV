"""Single-flight stdio round trips to the synthetic Swift fixture only."""
import argparse
import csv
import json
import math
import signal
import statistics
import subprocess
import sys
from pathlib import Path
from time import perf_counter_ns

MODES = ("ping", "EMV-000", "EMV-160", "EMV-750")
FIELDS = ("mode", "sequence", "request_bytes", "response_bytes", "io_ns", "total_ns")
WARMUP, ROUNDS = 32, 500


def require(value, reason):
    if not value:
        raise ValueError(reason)


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"


def expected_state(mode):
    count = int(mode[-3:])
    controls = [
        f'[{i:03d}] Button "示例操作 {i:03d}" x={100 + 80 * (i % 10)} '
        f'y={100 + 10 * (i // 10)} w=80 h=24'
        for i in range(count)
    ]
    return {
        "content": [{"type": "text",
                     "text": "\n".join(["State: v1", f"Fixture: {mode}", *controls])}],
        "isError": False,
        "structuredContent": {"tree": {"fresh_nodes": count, "cached_nodes": 0},
                              "capture": False, "screenshot_attached": False},
    }


def roundtrip(child, request):
    start = perf_counter_ns()
    wire = encode(request)
    sending = perf_counter_ns()
    child.stdin.write(wire)
    child.stdin.flush()
    raw = child.stdout.readline()
    received = perf_counter_ns()
    data = json.loads(raw)
    end = perf_counter_ns()
    require(raw.endswith(b"\n") and data["id"] == request["id"], "bad frame or response id")
    require(data["jsonrpc"] == "2.0" and "error" not in data, "unexpected JSON-RPC reply")
    return data["result"], (len(wire), len(raw), received - sending, end - start)


def ordered_modes(round_index):
    offset = round_index % len(MODES)
    return MODES[offset:] + MODES[:offset]


def exercise(child):
    expected = {mode: {} if mode == "ping" else expected_state(mode) for mode in MODES}
    hello, _ = roundtrip(child, {
        "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "capabilities": {}, "protocolVersion": "2025-11-25",
            "clientInfo": {"name": "local-fixture", "version": "1"}}})
    require(hello["serverInfo"]["version"] == "0.10.6", "unexpected upstream version")
    child.stdin.write(encode({"jsonrpc": "2.0", "method": "notifications/initialized"}))
    child.stdin.flush()
    rows = []
    sequence = 100000
    for index in range(WARMUP + ROUNDS):
        for mode in ordered_modes(index):
            request = {"jsonrpc": "2.0", "id": sequence, "method": "ping"}
            if mode != "ping":
                request["method"] = "tools/call"
                request["params"] = {"name": "get_app_state", "arguments": {
                    "app": mode, "screenshot": False, "ocr": False}}
            result, timings = roundtrip(child, request)
            # Check every byte of the decoded tree outside the timed interval.
            require(result == expected[mode], "unexpected synthetic payload")
            if index >= WARMUP:
                rows.append(dict(zip(FIELDS, (mode, sequence, *timings))))
            sequence += 1
    return rows


def timeout(_signum, _frame):
    raise TimeoutError("isolated transport fixture did not respond")


def run(binary):
    path = binary.resolve(strict=True)
    require(path.name == "fixture", "use the temporary executable built by check-transport.sh")
    environment = {"PATH": "/usr/bin:/bin", "HOME": str(path.parent), "TMPDIR": str(path.parent)}
    signal.signal(signal.SIGALRM, timeout)
    with subprocess.Popen([str(path)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          cwd=path.parent, env=environment) as child:
        signal.alarm(60)
        try:
            rows = exercise(child)
            child.stdin.close()  # The pinned reader exits on EOF.
            require(child.wait(timeout=5) == 0, "fixture failed")
        finally:
            signal.alarm(0)
            if child.poll() is None:
                child.kill()
    return rows


def summarize(rows):
    require(len(rows) == ROUNDS * len(MODES), "unexpected row count")
    first = 100000 + WARMUP * len(MODES)
    for i, row in enumerate(rows):
        cycle, slot = divmod(i, len(MODES))
        require(row["mode"] == ordered_modes(cycle + WARMUP)[slot], "out of order")
        require(int(row["sequence"]) == first + i, "missing sequence number")
        require(0 < int(row["io_ns"]) <= int(row["total_ns"]), "invalid time")
    print("mode,n,request_bytes,response_bytes,io_p50_ms,io_p95_ms,total_p50_ms,total_p95_ms")
    for mode in MODES:
        group = [r for r in rows if r["mode"] == mode]
        sizes = [(int(r["request_bytes"]), int(r["response_bytes"])) for r in group]
        require(len(set(sizes)) == 1 and min(sizes[0]) > 0, "size changed within a condition")
        parts = []
        for key in ("io_ns", "total_ns"):
            values = sorted(int(r[key]) / 1e6 for r in group)
            parts += [f"{statistics.median(values):.4f}", f"{values[math.ceil(.95*len(values))-1]:.4f}"]
        print(mode, len(group), *sizes[0], *parts, sep=",")


def main():
    parser = argparse.ArgumentParser()
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--fixture", type=Path)
    choice.add_argument("--summary", type=Path)
    parser.add_argument("--raw", action="store_true")
    args = parser.parse_args()
    if args.summary:
        with args.summary.open(newline="") as stream:
            summarize(list(csv.DictReader(stream)))
    else:
        rows = run(args.fixture)
        if args.raw:
            writer = csv.DictWriter(sys.stdout, fieldnames=FIELDS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
        else:
            summarize(rows)


if __name__ == "__main__":
    main()
