# MKVStudio 0.6.4 (build 13) native preview verification

Status: candidate only. No native compile, test result, package or performance number reported yet.
Exact prior released baseline for output code: af3d349fd56cfadb5dc99d10fe5ff82def138a56. The patch under test is ca249bc46d5f8c975f2da68aebf5daf5a3649040.
The native preview workflow on codex/process-output-0.6.4 builds the standalone optimized application
with existing verified embedded console tools; runs the complete check-engine.py integration suite
(including lineFraming, boundedOutput, cancellation, routing and real local remux checks); verifies
and archives ZIP/DMG checksums. The workflow does not publish a release or modify Homebrew.

## Process output benchmark

Scripts/check-process-output-performance.py extracts the exact v0.6.3 ProcessRunner source with git show
and compiles it separately from the candidate source, with identical Swift 6 Release flags and
Performance/ProcessOutputBenchmark.swift. Each binary runs actual ProcessRunner.run with local /bin/cat
against two generated datasets: ~35k metadata-only UTF-8 records, and 60k diagnostic lines with CR/LF,
progress slots, output capture truncation and a final unterminated line. No real media/network or user
configuration. Both warmups and all 5 AB/BA pairs must match independent byte capture and mailbox
reference exactly, including final progress, exit status and output size. JSON captures checksums,
raw wall/CPU time and median/min/max of each metric. No timing assertion on noisy hosted hardware.
Wall/CPU excludes report serialization; child CPU is separate from wrapper CPU via getrusage.
RSS and peak memory footprint (bytes if reported by macOS /usr/bin/time -l) are process-lifetime
measurements including startup/result serialization; report null if absent, do not claim physical
footprint from RSS. This is a synthetic ProcessRunner micro-workload only, not a full GUI/real-media
performance profile; the batch log trimming path is covered by integration behavior, not this timing.
Run from a disposable native checkout with full git ancestry:
`python3 Scripts/check-process-output-performance.py --report build/process-output-performance.json`.
Artifacts include the raw JSON and integration output. Do not publish until CI verifies exact head.
