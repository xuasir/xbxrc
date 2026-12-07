"""读取本次14秒系统窗口，保留统计和少量相关事件，供后续复算。"""
import collections
import gzip
import json
import re
import subprocess
from pathlib import Path

OUT = Path(__file__).resolve().parent
PREDICATE = (
    '(processID == 82175 OR processID == 82407 OR processID == 82415 '
    'OR subsystem CONTAINS[c] "wifi") AND '
    '(messageType == error OR messageType == fault OR category == "WebRTC" '
    'OR category CONTAINS[c] "WebGL" OR eventMessage CONTAINS[c] "texImage" '
    'OR eventMessage CONTAINS[c] "getError" OR eventMessage CONTAINS[c] "roam" '
    'OR eventMessage CONTAINS[c] "disassoc" OR eventMessage CONTAINS[c] "scan")'
)
command = [
    '/usr/bin/log', 'show', '--style', 'json', '--info', '--debug',
    '--start', '2026-12-07 13:51:32', '--end', '2026-12-07 13:51:46',
    '--predicate', PREDICATE,
]
result = subprocess.run(command, capture_output=True, text=True, timeout=55)
if result.returncode:
    raise SystemExit(result.stderr)
rows = json.loads(result.stdout)

def redact(message):
    message = re.sub(r'https?://\S+', '[url]', message)
    message = re.sub(r'\b(?:\d{1,3}\.){3}\d{1,3}\b', '[ip]', message)
    message = re.sub(r'\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b', '[mac]', message)
    return message

thin = [
    {
        'timestamp': row['timestamp'], 'processID': row['processID'],
        'subsystem': row.get('subsystem'), 'category': row.get('category'),
        'messageType': row.get('messageType'), 'formatString': row.get('formatString'),
        'message': redact(row.get('eventMessage', '')),
    }
    for row in rows
]
incidents = [row for row in thin if row['messageType'] in ('Error', 'Fault')]
wifi = [row for row in thin if 'wifi' in (row['subsystem'] or '').lower()]
enqueue = [row for row in thin if 'LocalSampleBufferDisplayLayer::enqueueVideoFrame' in row['message']]
delay = re.compile(r'delay since last frame is ([\d.]+) ms')
long_enqueue = [row for row in enqueue if (match := delay.search(row['message'])) and float(match[1]) >= 70]
gl = [row for row in thin if any(term in row['message'] for term in ('texImage', 'getError'))]
summary = {
    'command': command, 'exitCode': result.returncode, 'selectedRows': len(thin),
    'processCounts': dict(collections.Counter(row['processID'] for row in thin)),
    'categoryCounts': dict(collections.Counter(row['category'] for row in thin)),
    'errorCount': len(incidents),
    'errorCountsBySecond': dict(collections.Counter(row['timestamp'][11:19] for row in incidents)),
    'errorFormatCounts': dict(collections.Counter(row['formatString'] for row in incidents)),
    'errorFirst': incidents[:3], 'errorLast': incidents[-3:],
    'wifiCount': len(wifi), 'wifi': wifi,
    'enqueueCount': len(enqueue), 'longEnqueue': long_enqueue,
    'glCount': len(gl), 'glFirst': gl[:12],
}
(OUT / 'system-window.jsonl.gz').write_bytes(gzip.compress(
    ''.join(json.dumps(row, ensure_ascii=False) + '\n' for row in thin).encode(), mtime=0,
))
(OUT / 'system-window-summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({key: value for key, value in summary.items() if key not in ('wifi', 'command')}, ensure_ascii=False))
