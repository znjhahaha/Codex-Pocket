use super::*;
use std::time::{Duration, Instant};

fn history_reads(f: &Fixture) -> usize {
    f.executor.runtime.calls.iter().filter(|c| c.1 == "thread/turns/list").count()
}
fn running(f: &mut Fixture, id: &str) -> NativeMapping {
    let mapping = f.start(id, Role::Coordinator);
    f.executor.runtime.turns.insert(mapping.thread_id.clone(), vec![json!({"id":mapping.turn_id,"status":"inProgress","items":[]})]);
    mapping
}
fn status(f: &mut Fixture, id: &str) -> ExecutionStatus {
    generation_status(f, id, "host-1").unwrap()
}

#[test]
fn ux9_without_a_reuse_window_every_inquiry_reads_native_history() {
    let mut f = Fixture::new();
    let mapping = running(&mut f, "turn");
    let before = history_reads(&f);
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping));
    assert_eq!(history_reads(&f), before + 2);
}

#[test]
fn ux9_a_turn_the_stream_reports_is_not_read_from_history_on_every_beat() {
    let mut f = Fixture::new();
    f.executor.runtime.status_reuse = Duration::from_secs(10);
    let mapping = running(&mut f, "turn");
    let before = history_reads(&f);
    for _ in 0..5 {
        assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    }
    assert_eq!(history_reads(&f), before, "a turn just started is known to be running");
    // Evidence grown old is renewed by one reading, not one per inquiry.
    f.executor.evidence.insert("turn".into(), Instant::now().checked_sub(Duration::from_secs(11)).unwrap());
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    assert_eq!(history_reads(&f), before + 1);
    // An event of the turn is evidence too.
    f.executor.evidence.insert("turn".into(), Instant::now().checked_sub(Duration::from_secs(11)).unwrap());
    f.event(1, Value::Null, "item/started", &mapping, json!({"item":{"id":"cmd","type":"commandExecution","command":"ls"}}));
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    assert_eq!(history_reads(&f), before + 1);
    // Its end arrives through the stream and is final at once.
    f.event(2, Value::Null, "turn/completed", &mapping, json!({"turn":{"id":mapping.turn_id,"status":"completed","items":[]}}));
    assert!(matches!(status(&mut f, "turn"), ExecutionStatus::Completed(..)));
    assert_eq!(history_reads(&f), before + 1);
}

#[test]
fn ux9_reuse_never_outlives_a_gap_or_an_interrupt() {
    let mut f = Fixture::new();
    f.executor.runtime.status_reuse = Duration::from_secs(10);
    let mapping = running(&mut f, "turn");
    let before = history_reads(&f);
    f.executor.event_gap = true;
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Unknown);
    f.executor.event_gap = false;
    assert_eq!(status(&mut f, "turn"), ExecutionStatus::Running(mapping.clone()));
    assert_eq!(history_reads(&f), before);
    f.executor.interrupt(mapping.clone()).unwrap();
    f.executor.runtime.turns.insert(mapping.thread_id.clone(), vec![json!({"id":mapping.turn_id,"status":"interrupted","items":[]})]);
    assert!(matches!(status(&mut f, "turn"), ExecutionStatus::Interrupted(..)), "an interrupted turn is read afresh");
    assert_eq!(history_reads(&f), before + 1);
}
