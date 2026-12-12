"""Public lifecycle gate fixtures verify successful and failing client contracts."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
SCRIPT=Path(os.environ.get('STREAMING_LIFECYCLE_GATE_SCRIPT', ROOT/'.agents/skills/analyze-runtime-logs/scripts/trace_streaming_session_lifecycle_gate.py'))
FIXTURES=ROOT/'tests/fixtures/streaming-session-lifecycle'
spec=importlib.util.spec_from_file_location('streaming_lifecycle_gate',SCRIPT)
gate=importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


class StreamingLifecycleGateTests(unittest.TestCase):
    def test_source_fingerprint_binding(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/'trace.jsonl'
            build={'event':'runtimeBuildInfo','seq':0,'payload':{'buildFingerprint':{'git_commit_short':'02f6db4','source_fingerprint_sha256':'a'*64}}}
            path.write_text(json.dumps(build)+'\n'+(FIXTURES/'pass-recovery-stable.jsonl').read_text())
            self.assertEqual(gate.audit([path],expected_source_sha256='a'*64)['lifecycleGate'],'PASS')
            result=gate.audit([path],expected_source_sha256='b'*64)
            self.assertIn('buildSourceMismatch',{item['code'] for item in result['evidenceGaps']})

    def test_fault_matrix(self):
        for case in json.loads((FIXTURES/'cases.json').read_text()):
            files=case.get('files') or [case['file']]
            with self.subTest(case=files):
                report=gate.audit([FIXTURES/file for file in files],**case['options'])
                self.assertEqual(report['lifecycleGate'],case['gate'],report)
                codes={item['code'] for item in report['violations']+report['evidenceGaps']}
                self.assertEqual(codes,set(case['codes']),report)

    def test_exit_status_and_freshness(self):
        for fixture, expected in [('pass-recovery-stable.jsonl',0),('fail-close-leak.jsonl',2)]:
            process=subprocess.run([sys.executable,'-B',str(SCRIPT),str(FIXTURES/fixture)],capture_output=True,text=True)
            self.assertEqual(process.returncode,expected,process.stdout+process.stderr)
            self.assertIn('lifecycleGate',json.loads(process.stdout))
        report=gate.audit([FIXTURES/'pass-recovery-stable.jsonl'],max_age_seconds=-1)
        self.assertEqual(report['lifecycleGate'],'FAIL')
        self.assertIn('staleTrace',{item['code'] for item in report['evidenceGaps']})

    def test_native_engine_layered_trace_and_budget_gate(self):
        base_rows=(FIXTURES/'pass-recovery-stable.jsonl').read_text().strip().splitlines()
        native_static={
            'schemaVersion': 3, 'seq': 20, 'tsMs': 1793150004100, 'traceProfile': 'production',
            'dimension': 'lifecycle', 'importance': 'key', 'category': 'event',
            'domain': 'native-rtc', 'event': 'localOfferReady', 'sessionId': 'session',
            'payload': {'engine': 'native', 'layer': 'static', 'backend': 'libwebrtc', 'autoSignal': True},
        }
        native_health={
            'schemaVersion': 3, 'seq': 21, 'tsMs': 1793150005100, 'traceProfile': 'production',
            'dimension': 'media_supply', 'importance': 'key', 'category': 'state',
            'domain': 'native-rtc', 'event': 'healthSnapshot', 'sessionId': 'session',
            'payload': {
                'engine': 'native', 'layer': 'dynamic', 'connectionState': 'connected',
                'ownerState': 'stable-serving', 'faultDomain': 'none', 'issueChain': 'steady:healthy',
                'videoHealth': 'healthy', 'presentationHealth': 'healthy', 'networkPressure': 'low',
                'displayStable': True, 'cleanAnchorCommitted': True, 'presentTailP95Ms': 7.5,
            },
        }
        native_action={
            'schemaVersion': 3, 'seq': 22, 'tsMs': 1793150006100, 'traceProfile': 'production',
            'dimension': 'recovery', 'importance': 'key', 'category': 'decision',
            'domain': 'native-rtc', 'event': 'supervisionAction', 'sessionId': 'session',
            'payload': {'engine': 'native', 'layer': 'dynamic', 'level': 'L1', 'action': 'requestKeyframe', 'reason': 'nack-burst'},
        }
        native_closed={
            'schemaVersion': 3, 'seq': 23, 'tsMs': 1793150011500, 'traceProfile': 'production',
            'dimension': 'lifecycle', 'importance': 'key', 'category': 'event',
            'domain': 'native-rtc', 'event': 'sessionClosed', 'sessionId': 'session',
            'payload': {'engine': 'native', 'layer': 'lifecycle', 'videoFramesForwarded': 600},
        }
        with tempfile.TemporaryDirectory() as directory:
            # 1) 正常纯原生分层会话 -> PASS
            ok_path=Path(directory)/'native-pass.jsonl'
            ok_path.write_text('\n'.join(base_rows+[json.dumps(r) for r in (native_static, native_health, native_action, native_closed)])+'\n')
            ok_report=gate.audit([ok_path], require_recovery=True, require_cleanup=True, require_closed=True)
            self.assertEqual(ok_report['lifecycleGate'], 'PASS', ok_report)
            self.assertEqual(ok_report['summary']['native']['staticMetaEvents'], 1)
            self.assertEqual(ok_report['summary']['native']['healthSnapshots'], 1)
            self.assertEqual(ok_report['summary']['native']['supervisionActions'], 1)
            self.assertLessEqual(ok_report['summary']['native']['maxRowBytes'], 4096)

            # 2) 单条原生记录超 4096B -> FAIL
            oversized=dict(native_health, payload={**native_health['payload'], 'bloat': 'x'*4200})
            big_path=Path(directory)/'native-oversized.jsonl'
            big_path.write_text('\n'.join(base_rows+[json.dumps(r) for r in (native_static, oversized, native_closed)])+'\n')
            big_report=gate.audit([big_path])
            self.assertEqual(big_report['lifecycleGate'], 'FAIL')
            self.assertIn('nativeTraceRowBudgetExceeded', {item['code'] for item in big_report['violations']})

            # 3) 原生会话未关闭 -> FAIL
            leak_path=Path(directory)/'native-unclosed.jsonl'
            leak_path.write_text('\n'.join(base_rows+[json.dumps(r) for r in (native_static, native_health)])+'\n')
            leak_report=gate.audit([leak_path])
            self.assertEqual(leak_report['lifecycleGate'], 'FAIL')
            self.assertIn('nativeSessionUnclosed', {item['code'] for item in leak_report['violations']})

            # 4) 原生健康快照缺失六维字段 -> FAIL
            incomplete=dict(native_health, payload={'engine': 'native', 'layer': 'dynamic', 'connectionState': 'connected'})
            inc_path=Path(directory)/'native-missing-fields.jsonl'
            inc_path.write_text('\n'.join(base_rows+[json.dumps(r) for r in (native_static, incomplete, native_closed)])+'\n')
            inc_report=gate.audit([inc_path])
            self.assertEqual(inc_report['lifecycleGate'], 'FAIL')
            self.assertIn('nativeSupervisionFieldsMissing', {item['code'] for item in inc_report['violations']})


if __name__=='__main__':
    unittest.main()
