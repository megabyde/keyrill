//! Compare the production session with the independent desktop histories.
//! The editor below models verified writes only. The real clients run in Hosted desktop.
#![forbid(unsafe_code)]

#[path = "../../../tools/desktop/history.rs"]
mod history;

use keyrill_core::inference::{Dictionaries, Policy};
use keyrill_core::model::Model;
use keyrill_core::session::{Action, Context, Disposition, Event, Mode, Outcome, Session};
use keyrill_core::vocabulary::Vocabulary;

struct Field {
    text: Vec<u16>,
    caret: usize,
    mark: Option<usize>,
}

impl Field {
    fn new(prefix: &str) -> Self {
        let text: Vec<_> = prefix.encode_utf16().collect();
        Self {
            caret: text.len(),
            text,
            mark: None,
        }
    }

    // These histories only move within an ASCII word. Both prefixes end in Space.
    fn context(&self) -> Context {
        if self.caret == 0 || self.text[self.caret - 1] == 32 {
            Context::Boundary
        } else {
            Context::Ineligible
        }
    }

    // Check who handles each key. A final text check alone would miss the engine
    // taking ownership of a suffix after a focus change or a mid-word insertion.
    fn required(&self, key: u8) -> (Action, Disposition) {
        let boundary = self.context() == Context::Boundary;
        let owned = self.mark.is_some();
        match key {
            b'@' | b'<' | b'>' if owned => (Action::Finish, Disposition::Pass),
            b'@' | b'<' | b'>' => (Action::Pass, Disposition::Pass),
            b'E' => (Action::Finish, Disposition::Consumed),
            b'a'..=b'z' if owned && boundary => (Action::Finish, Disposition::Replan),
            b'a'..=b'z' if !owned && !boundary => (Action::Pass, Disposition::Pass),
            b'_' if !owned => (Action::Pass, Disposition::Pass),
            _ => (Action::Mark, Disposition::Consumed),
        }
    }

    fn key(
        &mut self,
        key: u8,
        session: &mut Session,
        model: &Model<'_>,
        dictionaries: Dictionaries<'_>,
    ) -> Result<(), &'static str> {
        let event = match key {
            b'a'..=b'z' => Event::Text(vec![u16::from(key)]),
            b'_' => Event::Text(vec![32]),
            b'-' => Event::Backspace,
            b'K' => Event::Manual,
            b'Z' => Event::Reverse,
            b'E' => Event::Escape,
            b'<' | b'>' | b'@' => Event::Finish,
            _ => return Err("unknown key"),
        };
        for _ in 0..2 {
            // Both adapters query the boundary only when starting a word. After
            // Space the first proposal must finish without a fresh context read.
            let context = if self.mark.is_none() && matches!(event, Event::Text(_)) {
                self.context()
            } else {
                Context::Ineligible
            };
            let plan = session
                .propose_with_inference(
                    &event,
                    Mode::En,
                    context,
                    model,
                    dictionaries,
                    Policy::default(),
                )
                .map_err(|_| "proposal failed")?;
            if (plan.action, plan.disposition) != self.required(key) {
                return Err("wrong operation or key disposition");
            }
            let start = self.mark.unwrap_or(self.caret);
            if self.text[start..self.caret] != plan.expected {
                return Err("wrong preimage");
            }
            if matches!(plan.action, Action::Mark | Action::Finish) {
                let replacement = plan.text.iter().copied();
                self.text.splice(start..self.caret, replacement);
                self.caret = start + plan.text.len();
                let keep = plan.action == Action::Mark && !plan.text.is_empty();
                self.mark = keep.then_some(start);
                if self.text[start..self.caret] != plan.text {
                    return Err("failed edit readback");
                }
            }
            session
                .acknowledge(plan.id, Outcome::Verified)
                .map_err(|_| "acknowledgement failed")?;
            if session.has_pending() || session.has_word() != self.mark.is_some() {
                return Err("ownership mismatch");
            }
            match plan.disposition {
                Disposition::Consumed => return Ok(()),
                Disposition::Replan => continue,
                Disposition::Pass => {
                    match key {
                        b'<' if self.caret > 0 => self.caret -= 1,
                        b'>' if self.caret < self.text.len() => self.caret += 1,
                        b'@' => session.reset(),
                        b'a'..=b'z' | b'_' => {
                            let unit = if key == b'_' { 32 } else { u16::from(key) };
                            self.text.insert(self.caret, unit);
                            self.caret += 1;
                        }
                        _ => return Err("invalid host edit"),
                    }
                    return Ok(());
                }
            }
        }
        Err("more than one replan")
    }
}

fn replay(last: u16) {
    let model = Model::embedded().unwrap();
    let empty = Vocabulary::parse(b"").unwrap();
    let dictionaries = Dictionaries {
        en: Some(&empty),
        ru: Some(&empty),
        learned: &[],
    };
    // Include a surrogate pair before the editable suffix.
    let prefixes = ["A 🦀 ", "Б "];
    let mut checkpoints = 0;
    let mut keys = 0;
    for seed in 0..=last {
        let mut fields = prefixes.map(Field::new);
        let mut active: usize = 0;
        let mut session = Session::default();
        for (index, step) in history::generate(seed).into_iter().enumerate() {
            for (offset, key) in step.keys.bytes().enumerate() {
                let result = fields[active].key(key, &mut session, &model, dictionaries);
                if let Err(reason) = result {
                    panic!("history_seed={seed} step={index} key={offset} {reason}");
                }
                if key == b'@' {
                    active ^= 1;
                }
                keys += 1;
            }
            assert_eq!(active, step.field, "history_seed={seed} step={index}");
            for (i, field) in fields.iter().enumerate() {
                let suffix = step.documents[i].encode_utf16();
                let expected = prefixes[i].encode_utf16().chain(suffix);
                assert!(
                    field.text.iter().copied().eq(expected) && field.caret == field.text.len(),
                    "history_seed={seed} step={index} field={i} document or caret mismatch"
                );
            }
            checkpoints += 1;
        }
    }
    let seeds = u32::from(last) + 1;
    println!("Passed desktop replay seeds={seeds} checkpoints={checkpoints} keys={keys}");
}

#[test]
fn desktop_sample() {
    replay(511);
}

#[test]
#[ignore = "full release sweep in verify"]
fn every_desktop_seed() {
    replay(u16::MAX);
}
