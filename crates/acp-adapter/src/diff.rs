//! Unified diffs for file changes an agent reports as whole old and new texts.
use std::fmt::Write;

const CONTEXT: usize = 3;
/// Past this many edits the changed middle is shown as one replacement instead of being searched.
const MAX_EDITS: usize = 1500;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Op {
    Keep,
    Remove,
    Add,
}

/// Hunks only (`@@ -a,b +c,d @@` and their lines), without file headers. Empty when the texts are equal.
pub fn unified(old: &str, new: &str) -> String {
    let a: Vec<&str> = old.split_inclusive('\n').collect();
    let b: Vec<&str> = new.split_inclusive('\n').collect();
    render(&a, &b, &script(&a, &b))
}

fn script(a: &[&str], b: &[&str]) -> Vec<Op> {
    let prefix = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let (a_rest, b_rest) = (&a[prefix..], &b[prefix..]);
    let suffix = a_rest.iter().rev().zip(b_rest.iter().rev()).take_while(|(x, y)| x == y).count();
    let mut ops = vec![Op::Keep; prefix];
    ops.extend(middle(&a_rest[..a_rest.len() - suffix], &b_rest[..b_rest.len() - suffix]));
    ops.extend(std::iter::repeat_n(Op::Keep, suffix));
    ops
}

/// Myers' shortest edit script over lines that share neither a first nor a last line.
fn middle(a: &[&str], b: &[&str]) -> Vec<Op> {
    let replace = || {
        let mut ops = vec![Op::Remove; a.len()];
        ops.extend(std::iter::repeat_n(Op::Add, b.len()));
        ops
    };
    if a.is_empty() || b.is_empty() {
        return replace();
    }
    let (n, m) = (a.len() as isize, b.len() as isize);
    let max = (a.len() + b.len()).min(MAX_EDITS) as isize;
    let offset = max + 1;
    let mut v = vec![0isize; (2 * max + 3) as usize];
    // Before each round, the part of `v` that round can read: enough to walk the path back.
    let mut trace: Vec<Vec<isize>> = Vec::new();
    let mut reached = None;
    'search: for d in 0..=max {
        trace.push(v[(offset - d - 1) as usize..=(offset + d + 1) as usize].to_vec());
        let mut k = -d;
        while k <= d {
            let index = (offset + k) as usize;
            let mut x = if k == -d || (k != d && v[index - 1] < v[index + 1]) {
                v[index + 1]
            } else {
                v[index - 1] + 1
            };
            let mut y = x - k;
            while x < n && y < m && a[x as usize] == b[y as usize] {
                x += 1;
                y += 1;
            }
            v[index] = x;
            if x >= n && y >= m {
                reached = Some(d);
                break 'search;
            }
            k += 2;
        }
    }
    let Some(distance) = reached else {
        return replace();
    };
    let mut ops = Vec::with_capacity(a.len() + b.len());
    let (mut x, mut y) = (n, m);
    for d in (0..=distance).rev() {
        let seen = &trace[d as usize];
        let at = |k: isize| seen[(k + d + 1) as usize];
        let k = x - y;
        let previous = if k == -d || (k != d && at(k - 1) < at(k + 1)) { k + 1 } else { k - 1 };
        let (px, py) = (at(previous), at(previous) - previous);
        while x > px && y > py {
            ops.push(Op::Keep);
            x -= 1;
            y -= 1;
        }
        if d > 0 {
            ops.push(if x == px { Op::Add } else { Op::Remove });
        }
        (x, y) = (px, py);
    }
    ops.reverse();
    ops
}

fn render(a: &[&str], b: &[&str], ops: &[Op]) -> String {
    let changed: Vec<usize> =
        ops.iter().enumerate().filter(|(_, op)| **op != Op::Keep).map(|(index, _)| index).collect();
    let (mut old_at, mut new_at) = (Vec::with_capacity(ops.len()), Vec::with_capacity(ops.len()));
    let (mut i, mut j) = (0, 0);
    for op in ops {
        old_at.push(i);
        new_at.push(j);
        i += usize::from(*op != Op::Add);
        j += usize::from(*op != Op::Remove);
    }
    let mut out = String::new();
    let mut first = 0;
    while first < changed.len() {
        let mut last = first;
        while last + 1 < changed.len() && changed[last + 1] - changed[last] - 1 <= 2 * CONTEXT {
            last += 1;
        }
        let from = changed[first].saturating_sub(CONTEXT);
        let to = (changed[last] + CONTEXT + 1).min(ops.len());
        let old_count = ops[from..to].iter().filter(|op| **op != Op::Add).count();
        let new_count = ops[from..to].iter().filter(|op| **op != Op::Remove).count();
        // A side with no lines names the line before the hunk, as `diff -u` does.
        let old_start = old_at[from] + usize::from(old_count > 0);
        let new_start = new_at[from] + usize::from(new_count > 0);
        let _ = writeln!(out, "@@ -{old_start},{old_count} +{new_start},{new_count} @@");
        for index in from..to {
            let (sign, line) = match ops[index] {
                Op::Keep => (' ', a[old_at[index]]),
                Op::Remove => ('-', a[old_at[index]]),
                Op::Add => ('+', b[new_at[index]]),
            };
            out.push(sign);
            out.push_str(line);
            if !line.ends_with('\n') {
                out.push_str("\n\\ No newline at end of file\n");
            }
        }
        first = last + 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Applies a diff made here to `old`; a wrong hunk position or count fails the test.
    fn apply(old: &str, diff: &str) -> String {
        let lines: Vec<&str> = old.split_inclusive('\n').collect();
        let (mut out, mut at) = (String::new(), 0);
        let mut rows = diff.split_inclusive('\n').peekable();
        while let Some(row) = rows.next() {
            if let Some(header) = row.strip_prefix("@@ -") {
                let (start, count) = header.split_once(' ').unwrap().0.split_once(',').unwrap();
                let (start, count): (usize, usize) = (start.parse().unwrap(), count.parse().unwrap());
                let target = if count == 0 { start } else { start - 1 };
                out.extend(lines[at..target].iter().copied());
                at = target;
                continue;
            }
            let (sign, text) = row.split_at(1);
            let bare = rows.peek().is_some_and(|next| next.starts_with('\\'));
            if bare {
                rows.next();
            }
            let text = if bare { text.strip_suffix('\n').unwrap() } else { text };
            match sign {
                " " | "-" => {
                    assert_eq!(lines[at], text, "context or removed line differs from the old text");
                    at += 1;
                    if sign == " " {
                        out.push_str(text);
                    }
                }
                "+" => out.push_str(text),
                other => panic!("unexpected row {other:?}"),
            }
        }
        out.extend(lines[at..].iter().copied());
        out
    }

    #[test]
    fn hunks_carry_three_lines_of_context_and_exact_positions() {
        let old = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n";
        let new = "a\nb\nc\nd\nE\nf\ng\nh\ni\nj\n";
        assert_eq!(unified(old, new), "@@ -2,7 +2,7 @@\n b\n c\n d\n-e\n+E\n f\n g\n h\n");
        assert_eq!(unified(old, old), "");
    }

    #[test]
    fn new_and_emptied_files_are_whole_file_hunks() {
        assert_eq!(unified("", "one\ntwo\n"), "@@ -0,0 +1,2 @@\n+one\n+two\n");
        assert_eq!(unified("one\ntwo\n", ""), "@@ -1,2 +0,0 @@\n-one\n-two\n");
    }

    #[test]
    fn distant_changes_are_separate_hunks_and_near_ones_share_one() {
        let old: String = (1..=30).map(|n| format!("line {n}\n")).collect();
        let far = old.replace("line 3\n", "three\n").replace("line 25\n", "twenty-five\n");
        assert_eq!(unified(&old, &far).matches("@@ -").count(), 2);
        let near = old.replace("line 3\n", "three\n").replace("line 9\n", "nine\n");
        assert_eq!(unified(&old, &near).matches("@@ -").count(), 1);
    }

    #[test]
    fn a_missing_final_newline_is_said() {
        let diff = unified("a\nb", "a\nb\n");
        assert_eq!(diff, "@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+b\n");
        assert_eq!(apply("a\nb", &diff), "a\nb\n");
    }

    #[test]
    fn every_diff_applies_back_to_the_new_text() {
        let base: Vec<String> = (0..120).map(|n| format!("row {}\n", n % 17)).collect();
        for seed in 0..40usize {
            let mut changed = base.clone();
            for step in 0..(seed % 7 + 1) {
                let at = (seed * 31 + step * 13) % changed.len();
                match (seed + step) % 3 {
                    0 => changed[at] = format!("changed {seed} {step}\n"),
                    1 => {
                        changed.remove(at);
                    }
                    _ => changed.insert(at, format!("added {seed} {step}\n")),
                }
            }
            let (old, new) = (base.concat(), changed.concat());
            assert_eq!(apply(&old, &unified(&old, &new)), new, "seed {seed}");
            assert_eq!(apply(&new, &unified(&new, &old)), old, "seed {seed} reversed");
        }
    }

    #[test]
    fn texts_too_different_to_search_are_still_a_valid_diff() {
        let old: String = (0..2000).map(|n| format!("old {n}\n")).collect();
        let new: String = (0..2000).map(|n| format!("new {n}\n")).collect();
        let diff = unified(&old, &new);
        assert!(diff.starts_with("@@ -1,2000 +1,2000 @@\n"));
        assert_eq!(apply(&old, &diff), new);
    }
}
