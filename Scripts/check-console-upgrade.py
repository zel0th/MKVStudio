"""Synthetic regression checks for the exact MKVToolNix 104.0 console bundle.

Fixtures are generated color bars/black frames, silent AAC and two invented
subtitle cues. The JSON contains small, independently hashed MP4/H.264 bytes;
no FFmpeg installation, network, real media or GUI is required by CI.
"""
from pathlib import Path
import base64
import hashlib
import json
import os
import re
import subprocess
import tempfile
import time
from isolated_tools import isolated_command

TOOLS = ('mkvmerge', 'mkvinfo', 'mkvextract', 'mkvpropedit')
source = Path(__file__).with_name('console-upgrade-fixtures.json')
fixtures = json.loads(source.read_text())
tools = Path(os.environ['MKVSTUDIO_TOOLS_DIRECTORY']).resolve(strict=True)


def run(tool, *args, cwd, timeout=30):
    command = isolated_command([str(tools / tool), *map(str, args)])
    result = subprocess.run(command, cwd=cwd, capture_output=True, timeout=timeout,
                            env={**os.environ, 'HOME': str(cwd), 'TMPDIR': str(cwd), 'LC_ALL': 'C'}, text=True)
    assert result.returncode in (0, 1), f'{tool} {args}: {result.returncode}\n{result.stdout}\n{result.stderr}'
    return result.stdout


def identify(path, cwd):
    return json.loads(run('mkvmerge', '--ui-language', 'en_US', '-J', path, cwd=cwd))


def track_id(document, kind):
    matches = [t['id'] for t in document['tracks'] if t['type'] == kind]
    assert len(matches) == 1, (kind, document['tracks'])
    return matches[0]


def timestamps(path, tid, output, cwd):
    run('mkvextract', '--ui-language', 'en_US', path, 'timestamps_v2', f'{tid}:{output}', cwd=cwd)
    return sorted(float(line) for line in output.read_text().splitlines() if line and not line.startswith('#'))


def avc_frames(path, tid, output, cwd):
    run('mkvextract', '--ui-language', 'en_US', path, 'tracks', f'{tid}:{output}', cwd=cwd)
    # The fixtures use one AVC VCL NAL (slice) per encoded frame. Annex B
    # start codes are protected by emulation-prevention bytes in the payload.
    types = [header[0] & 31 for header in re.findall(rb'\x00\x00(?:\x00)?\x01([^\x00])', output.read_bytes())]
    return sum(value in (1, 5) for value in types)


def ms(string):
    h, m, s, fraction = re.split(r'[:,]', string)
    return ((int(h) * 60 + int(m)) * 60 + int(s)) * 1000 + int(fraction)


with tempfile.TemporaryDirectory(prefix='mkvstudio-104-fixtures-') as name:
    root = Path(name)
    for tool in TOOLS:
        version = run(tool, '--version', cwd=root)
        assert re.match(r'^' + re.escape(tool) + r' v104\.0(?:\s|$)', version), version
    for filename, fixture in fixtures.items():
        data = base64.b64decode(fixture['base64'], validate=True)
        assert hashlib.sha256(data).hexdigest() == fixture['sha256'], filename
        (root / filename).write_bytes(data)

    for mode in ('longer-audio', 'shorter-audio'):
        original = root / (mode + '.mp4')
        original_hash = hashlib.sha256(original.read_bytes()).hexdigest()
        output = root / (mode + '.mkv')
        # Same global options and identify/extract routes used by MKVStudio.
        run('mkvmerge', '--ui-language', 'en_US', '--gui-mode', '-o', output, original, cwd=root)
        identified = identify(output, root)
        tid = track_id(identified, 'video')
        samples = timestamps(output, tid, root / (mode + '.timestamps.txt'), root)
        # Source FFprobe packet inventory: seven 200 ms H.264 frames. AAC
        # priming may shift the entire timeline; compare the relative times.
        assert avc_frames(output, tid, root / (mode + '.h264'), root) == 7, mode
        # timestamps_v2 includes one extra terminal duration boundary.
        assert len(samples) == 8, (mode, samples)
        assert all(abs((value - samples[0]) - index * 200) <= 1 for index, value in enumerate(samples)), (mode, samples)
        # Both subtitle cues have known unequal durations, including the last.
        subtitle_id = track_id(identified, 'subtitles')
        subtitle_file = root / (mode + '.srt')
        run('mkvextract', '--ui-language', 'en_US', output, 'tracks', f'{subtitle_id}:{subtitle_file}', cwd=root)
        text = subtitle_file.read_text(encoding='utf-8-sig').replace('\r\n', '\n')
        cues = re.findall(r'(\d\d:\d\d:\d\d,\d{3}) --> (\d\d:\d\d:\d\d,\d{3})[^\n]*\n([^\n]+)', text)
        actual = {label.strip(): ms(end) - ms(start) for start, end, label in cues}
        assert abs(actual.get('first synthetic cue', -1) - 450) <= 1 and abs(actual.get('last synthetic cue', -1) - 325) <= 1, (mode, actual, text)
        assert hashlib.sha256(original.read_bytes()).hexdigest() == original_hash
        print(f'PASS console 104 MP4 {mode}: 7 video frames, both subtitle durations, source unchanged', flush=True)

    raw = root / 'timing.h264'
    output = root / 'timing.mkv'
    run('mkvmerge', '--ui-language', 'en_US', '--gui-mode', '-o', output, raw, cwd=root)
    tid = track_id(identify(output, root), 'video')
    samples = timestamps(output, tid, root / 'timing.txt', root)
    # Synthetic 120-frame stream at 60000/1001 fps, no container timestamps.
    assert avc_frames(output, tid, root / "raw-extracted.h264", root) == 120
    assert len(samples) == 121, len(samples)
    maximum_error = max(abs(value - samples[0] - i * 1001 / 60) for i, value in enumerate(samples))
    assert maximum_error <= 1.01, (maximum_error, samples)
    print(f'PASS console 104 H.264 elementary stream: 120 timestamps, max error {maximum_error:.3f} ms', flush=True)

    ass = root / 'large.ass'
    with ass.open('w') as stream:
        stream.write('[Script Info]\nScriptType: v4.00+\nPlayResX: 640\nPlayResY: 480\n[V4+ Styles]\n'
                     'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n'
                     'Style: Default,Arial,20,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1\n'
                     '[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n')
        for i in range(50000):
            stream.write(f'Dialogue: 0,0:00:00.00,0:00:01.00,Default,,0,0,0,,Synthetic cue {i:05d}\n')
    started = time.monotonic()
    document = identify(ass, root)
    elapsed = time.monotonic() - started
    tid = track_id(document, 'subtitles')
    assert any(t['id'] == tid and t['codec'] == 'SubStationAlpha' and t['properties']['text_subtitles'] is True and t['properties'].get('codec_id', 'S_TEXT/ASS') == 'S_TEXT/ASS' for t in document['tracks']), document
    print(f'PASS console 104 large ASS: 50000 cues identified as ASS in {elapsed:.3f} s (30 s safety timeout)', flush=True)

    # Construct an intentionally malformed attachment name only in our fixture;
    # edit a same-length EBML string so even an upstream name sanitizer cannot
    # prevent the test from actually feeding a path-containing source name.
    cover = root / 'safe-cover.png'
    cover.write_bytes(base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZlV8AAAAASUVORK5CYII='))
    attached = root / 'attached.mkv'
    run('mkvmerge', '--ui-language', 'en_US', '-o', attached, root / 'timing.mkv',
        '--attachment-mime-type', 'image/png', '--attachment-name', 'safe-cover.png', '--attach-file', cover, cwd=root)
    attachment = identify(attached, root)['attachments']
    assert len(attachment) == 1 and attachment[0]['file_name'] == 'safe-cover.png', attachment
    aid = attachment[0]['id']
    safe, unsafe = b'safe-cover.png', b'../escape0.png'
    data = attached.read_bytes()
    assert len(safe) == len(unsafe) and data.count(safe) == 1
    malicious = root / 'path-attachment.mkv'
    malicious.write_bytes(data.replace(safe, unsafe, 1))
    isolated = root / 'extraction'; isolated.mkdir()
    # Implicit output: 104.0 must discard embedded path components. The
    # potentially vulnerable path still points inside this synthetic temp tree.
    run('mkvextract', '--ui-language', 'en_US', malicious, 'attachments', f'{aid}:', cwd=isolated)
    assert not (root / 'escape0.png').exists(), 'Implicit attachment output escaped its destination'
    assert (isolated / 'escape0.png').read_bytes() == cover.read_bytes()
    explicit = root / 'explicit.png'
    run('mkvextract', '--ui-language', 'en_US', malicious, 'attachments', f'{aid}:{explicit}', cwd=root)
    assert explicit.read_bytes() == cover.read_bytes()
    copied = root / 'copied.mkv'
    run('mkvmerge', '--ui-language', 'en_US', '-o', copied, malicious, cwd=root)
    attachments = identify(copied, root)['attachments']
    assert len(attachments) == 1 and attachments[0]['file_name'] == 'escape0.png', attachments
    print('PASS console 104 attachment paths: safe implicit name, explicit preview bytes, remux basename', flush=True)

print('5 console upgrade regression checks passed', flush=True)
