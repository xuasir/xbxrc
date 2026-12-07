//! 串流归档复用唯一写线程；按完整会话淘汰，首片和最近尾片独立于应用日志保留。
use std::collections::VecDeque;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, BufWriter, Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

use super::service::now_ms;

pub(super) const MAX_SESSIONS: usize = 8;
pub(super) const MAX_SESSION_BYTES: u64 = 128 * 1024 * 1024;
pub(super) const MAX_TOTAL_BYTES: u64 = 256 * 1024 * 1024;
const SEGMENT_BYTES: u64 = 16 * 1024 * 1024;
const MAX_SEGMENTS: usize = 8;
const CONTEXT_BYTES: usize = 64 * 1024;

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct SessionSegment {
    pub file_name: String,
    pub bytes: u64,
    pub rows: u64,
    pub first_sequence: u64,
    pub last_sequence: u64,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct SessionRecord {
    pub id: String,
    pub trace_run_id: String,
    pub profile: String,
    pub started_at_ms: u128,
    pub ended_at_ms: u128,
    pub state: String,
    pub start_observed: bool,
    pub dropped_rows: u64,
    pub sequence: u64,
    pub next_segment: u64,
    pub segments: Vec<SessionSegment>,
    session_id: Option<String>,
}

impl SessionRecord {
    pub fn bytes(&self) -> u64 {
        self.segments.iter().map(|segment| segment.bytes).sum()
    }

    pub fn public(&self) -> Value {
        json!({"id":self.id,"kind":"session","traceRunId":self.trace_run_id,
            "startedAtMs":self.started_at_ms,"endedAtMs":self.ended_at_ms,"state":self.state,
            "startObserved":self.start_observed,"storageDroppedRows":self.dropped_rows,
            "rangeTruncated":self.dropped_rows>0,"source":"stream","count":1,
            "available":!self.segments.is_empty(),"bytes":self.bytes(),"segmentCount":self.segments.len()})
    }
}

pub(super) struct SessionFiles {
    root: PathBuf,
    run: String,
    records: VecDeque<SessionRecord>,
    file: Option<BufWriter<File>>,
    context: VecDeque<(Vec<u8>, u64)>,
    context_bytes: usize,
    build: Option<(Vec<u8>, u64)>,
    dirty: bool,
    last_index: Instant,
    next_id: u64,
    segment_bytes: u64,
    max_segments: usize,
    max_total_bytes: u64,
}

impl SessionFiles {
    pub fn new(root: PathBuf, run: String) -> io::Result<Self> {
        let root = root.join("stream-sessions");
        // 索引有固定体积，启动只读取元数据，详细正文在导出时流式读取。
        let mut records: VecDeque<SessionRecord> = fs::read(root.join("index.json"))
            .ok()
            .filter(|bytes| bytes.len() <= 128 * 1024)
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        for record in &mut records {
            if record.state == "active" {
                record.state = "interrupted".into();
            }
            record.segments.retain_mut(|segment| {
                if !valid_file_name(&segment.file_name) {
                    return false;
                }
                if let Ok(metadata) = fs::metadata(root.join(&segment.file_name)) {
                    segment.bytes = metadata.len();
                    true
                } else {
                    record.dropped_rows += segment.rows;
                    false
                }
            });
        }
        recover_segments(&root, &mut records)?;
        records.retain(|record| !record.segments.is_empty());
        let mut state = Self {
            root,
            run,
            records,
            file: None,
            context: VecDeque::new(),
            context_bytes: 0,
            build: None,
            dirty: true,
            last_index: Instant::now(),
            next_id: 0,
            segment_bytes: SEGMENT_BYTES,
            max_segments: MAX_SEGMENTS,
            max_total_bytes: MAX_TOTAL_BYTES,
        };
        state.prune()?;
        Ok(state)
    }

    pub fn records(&self) -> Vec<SessionRecord> {
        self.records.iter().cloned().collect()
    }

    pub fn append(&mut self, bytes: &[u8], source_sequence: u64) -> io::Result<()> {
        let row: Value = serde_json::from_slice(bytes)?;
        let event = row["event"].as_str().unwrap_or_default();
        let at = row["tsMs"].as_u64().unwrap_or(0) as u128;
        let session = row["sessionId"].as_str();
        if event == "runtimeBuildInfo" {
            self.build = Some((bytes.to_vec(), source_sequence));
        }
        let explicit = event == "streamLogStarted";
        let fallback = event == "sessionCreated"
            || (event == "playbackObservationManifest" && row["payload"]["reason"] == "start");
        let active = self
            .records
            .front()
            .is_some_and(|record| record.state == "active");
        let same_session = session.is_some_and(|id| {
            self.records.front().is_some_and(|record| {
                record.trace_run_id == self.run && record.session_id.as_deref() == Some(id)
            })
        });
        if explicit || (fallback && !active && !same_session) {
            self.start(
                at,
                explicit,
                source_sequence,
                row["traceProfile"].as_str().unwrap_or("production"),
            )?;
        }
        let belongs = self.file.is_some()
            && self.records.front().is_some_and(|record| {
                (record.state == "active"
                    && (record.session_id.is_none() || session.is_none() || same_session))
                    || same_session
                    || matches!(
                        event,
                        "traceFlushObserved" | "traceBudgetNotice" | "traceProducerDrainObserved"
                    )
            });
        if belongs {
            if let Some(record) = self.records.front_mut() {
                if record.session_id.is_none() {
                    record.session_id = session.map(str::to_owned);
                }
                if record.state == "active" {
                    record.ended_at_ms = record.ended_at_ms.max(at);
                }
            }
            self.write(bytes, source_sequence)?;
            if event == "executionCleanupObserved" {
                self.records.front_mut().unwrap().state =
                    if row["payload"]["cleanupState"] == "completed" {
                        "completed"
                    } else {
                        "interrupted"
                    }
                    .into();
                self.flush(true)?;
            }
        }
        // 仅保留串流开始前的有限上下文；已归档流量沿正文直接前进。
        if !belongs && bytes.len() <= CONTEXT_BYTES {
            while self.context_bytes + bytes.len() > CONTEXT_BYTES {
                if let Some((old, _)) = self.context.pop_front() {
                    self.context_bytes -= old.len();
                } else {
                    break;
                }
            }
            self.context_bytes += bytes.len();
            self.context.push_back((bytes.to_vec(), source_sequence));
        }
        Ok(())
    }

    fn start(
        &mut self,
        at: u128,
        explicit: bool,
        source_sequence: u64,
        profile: &str,
    ) -> io::Result<()> {
        if let Some(record) = self
            .records
            .front_mut()
            .filter(|record| record.state == "active")
        {
            record.state = "interrupted".into();
        }
        self.flush(true)?;
        self.file = None;
        self.next_id += 1;
        self.records.push_front(SessionRecord {
            id: format!("{}-{}", now_ms(), self.next_id),
            trace_run_id: self.run.clone(),
            profile: profile.into(),
            started_at_ms: at,
            ended_at_ms: at,
            state: "active".into(),
            start_observed: explicit,
            dropped_rows: 0,
            sequence: 0,
            next_segment: 0,
            segments: Vec::new(),
            session_id: None,
        });
        self.open_segment(source_sequence)?;
        if let Some((build, sequence)) = self.build.clone() {
            self.write(&build, sequence)?;
        }
        let context = std::mem::take(&mut self.context);
        self.context_bytes = 0;
        for (bytes, sequence) in context {
            let recent = serde_json::from_slice::<Value>(&bytes)
                .ok()
                .is_some_and(|row| {
                    row["tsMs"]
                        .as_u64()
                        .is_some_and(|time| at.saturating_sub(time as u128) <= 10_000)
                        && row["event"] != "runtimeBuildInfo"
                        && row["event"] != "fileOpened"
                });
            if recent {
                self.write(&bytes, sequence)?;
            }
        }
        self.dirty = true;
        self.prune()?;
        self.flush(true)
    }

    fn open_segment(&mut self, source_sequence: u64) -> io::Result<()> {
        if let Some(file) = &mut self.file {
            file.flush()?;
        }
        self.file = None;
        fs::create_dir_all(&self.root)?;
        let record = self.records.front_mut().unwrap();
        if record.segments.len() >= self.max_segments {
            let removed = record.segments.remove(1); // 保留首片与最近尾片。
            fs::remove_file(self.root.join(&removed.file_name))?;
            record.dropped_rows += removed.rows;
        }
        record.next_segment += 1;
        let name = format!("session-{}-{}.jsonl", record.id, record.next_segment);
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(self.root.join(&name))?;
        self.file = Some(BufWriter::with_capacity(64 * 1024, file));
        record.segments.push(SessionSegment {
            file_name: name,
            bytes: 0,
            rows: 0,
            first_sequence: record.sequence + 1,
            last_sequence: record.sequence,
        });
        let header = serde_json::to_vec(
            &json!({"schemaVersion":3,"traceRunId":self.run,"tsMs":record.started_at_ms,
            "traceProfile":record.profile,"dimension":"core","importance":"essential","category":"state","domain":"trace","event":"fileOpened","sessionId":null,
            "payload":{"fileSequence":record.next_segment,"sessionArchive":true,"startObserved":record.start_observed,
                "storageDroppedRows":record.dropped_rows,"buildFingerprint":crate::build_info::current_build_fingerprint()}}),
        )?;
        self.write_line(&header, source_sequence)?;
        self.dirty = true;
        Ok(())
    }

    fn write(&mut self, bytes: &[u8], source_sequence: u64) -> io::Result<()> {
        if self.records.front().unwrap().segments.last().unwrap().bytes + bytes.len() as u64 + 96
            > self.segment_bytes
        {
            self.open_segment(source_sequence)?;
            self.prune()?;
        }
        self.write_line(bytes, source_sequence)
    }

    fn write_line(&mut self, bytes: &[u8], source_sequence: u64) -> io::Result<()> {
        let record = self.records.front_mut().unwrap();
        record.sequence += 1;
        let prefix = format!(
            "{{\"seq\":{},\"sourceSequence\":{source_sequence},",
            record.sequence
        );
        let file = self.file.as_mut().unwrap();
        file.write_all(prefix.as_bytes())?;
        file.write_all(&bytes[1..])?;
        if bytes.last() != Some(&b'\n') {
            file.write_all(b"\n")?;
        }
        let segment = record.segments.last_mut().unwrap();
        segment.bytes +=
            (prefix.len() + bytes.len() - 1 + usize::from(bytes.last() != Some(&b'\n'))) as u64;
        segment.rows += 1;
        segment.last_sequence = record.sequence;
        self.dirty = true;
        Ok(())
    }

    fn prune(&mut self) -> io::Result<()> {
        let mut total: u64 = self.records.iter().map(SessionRecord::bytes).sum();
        while self.records.len() > MAX_SESSIONS
            || (total > self.max_total_bytes && self.records.len() > 1)
        {
            let record = self.records.pop_back().unwrap();
            for segment in &record.segments {
                fs::remove_file(self.root.join(&segment.file_name))?;
            }
            total = total.saturating_sub(record.bytes());
            self.dirty = true;
        }
        Ok(())
    }

    pub fn flush(&mut self, force: bool) -> io::Result<()> {
        if let Some(file) = &mut self.file {
            file.flush()?;
        }
        self.prune()?;
        if self.dirty
            && (force || self.last_index.elapsed() >= Duration::from_secs(1))
            && self.root.exists()
        {
            let temporary = self.root.join("index.tmp");
            fs::write(&temporary, serde_json::to_vec(&self.records)?)?;
            fs::rename(temporary, self.root.join("index.json"))?;
            self.last_index = Instant::now();
            self.dirty = false;
        }
        Ok(())
    }

    pub fn interrupt(&mut self) -> io::Result<()> {
        if let Some(record) = self
            .records
            .front_mut()
            .filter(|record| record.state == "active")
        {
            record.state = "interrupted".into();
            self.dirty = true;
        }
        self.flush(true)?;
        self.file = None;
        Ok(())
    }
}

pub(super) fn valid_file_name(name: &str) -> bool {
    name.starts_with("session-")
        && name.ends_with(".jsonl")
        && name
            .bytes()
            .all(|ch| ch.is_ascii_digit() || matches!(ch, b'-' | b'.' | b'a'..=b'z'))
}

// 崩溃可能发生在正文flush与索引替换之间；只读每片头/尾各64KiB恢复最近事实。
fn recover_segments(
    root: &std::path::Path,
    records: &mut VecDeque<SessionRecord>,
) -> io::Result<()> {
    let entries = match fs::read_dir(root) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if !valid_file_name(&name) {
            continue;
        }
        let Some((id, segment_number)) = name
            .strip_prefix("session-")
            .and_then(|name| name.strip_suffix(".jsonl"))
            .and_then(|name| name.rsplit_once('-'))
        else {
            continue;
        };
        let Ok(segment_number) = segment_number.parse::<u64>() else {
            continue;
        };
        let mut file = File::open(entry.path())?;
        let length = file.metadata()?.len();
        let mut header = String::new();
        BufReader::new((&mut file).take(65536)).read_line(&mut header)?;
        let Ok(header) = serde_json::from_str::<Value>(&header) else {
            continue;
        };
        if header["payload"]["sessionArchive"] != true {
            continue;
        }
        let first = header["seq"].as_u64().unwrap_or(1);
        let mut tail = Vec::new();
        let tail_start = length.saturating_sub(65536);
        file.seek(SeekFrom::Start(tail_start))?;
        file.read_to_end(&mut tail)?;
        let last = tail
            .split(|byte| *byte == b'\n')
            .rev()
            .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
            .next()
            .unwrap_or_else(|| header.clone());
        if records.iter().all(|record| record.id != id) {
            records.push_back(SessionRecord {
                id: id.into(),
                trace_run_id: header["traceRunId"].as_str().unwrap_or_default().into(),
                profile: header["traceProfile"]
                    .as_str()
                    .unwrap_or("production")
                    .into(),
                started_at_ms: header["tsMs"].as_u64().unwrap_or(0) as u128,
                ended_at_ms: 0,
                state: "interrupted".into(),
                start_observed: header["payload"]["startObserved"] == true,
                dropped_rows: 0,
                sequence: 0,
                next_segment: 0,
                segments: Vec::new(),
                session_id: None,
            });
        }
        let record = records.iter_mut().find(|record| record.id == id).unwrap();
        record.sequence = record.sequence.max(last["seq"].as_u64().unwrap_or(first));
        record.next_segment = record.next_segment.max(segment_number);
        if record.state != "completed" {
            record.ended_at_ms = record
                .ended_at_ms
                .max(last["tsMs"].as_u64().unwrap_or(0) as u128);
        }
        record.dropped_rows = record.dropped_rows.max(
            header["payload"]["storageDroppedRows"]
                .as_u64()
                .unwrap_or(0),
        );
        let segment = SessionSegment {
            file_name: name,
            bytes: length,
            rows: last["seq"].as_u64().unwrap_or(first).saturating_sub(first) + 1,
            first_sequence: first,
            last_sequence: last["seq"].as_u64().unwrap_or(first),
        };
        if let Some(existing) = record
            .segments
            .iter_mut()
            .find(|existing| existing.file_name == segment.file_name)
        {
            *existing = segment;
        } else {
            record.segments.push(segment);
        }
    }
    for record in records.iter_mut() {
        record
            .segments
            .sort_by_key(|segment| segment.first_sequence);
        while record.segments.len() > MAX_SEGMENTS {
            let removed = record.segments.remove(1);
            fs::remove_file(root.join(removed.file_name))?;
            record.dropped_rows += removed.rows;
        }
    }
    records
        .make_contiguous()
        .sort_by_key(|record| std::cmp::Reverse(record.started_at_ms));
    Ok(())
}

#[cfg(test)]
#[path = "session_records.test.rs"]
mod tests;
