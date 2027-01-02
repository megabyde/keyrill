//! Synthetic English-mode histories shared by the disposable desktop guests.
//! No production layout, session or inference code is linked into the model.

const WORD: &str = "cgbcjr";
const LETTERS: &[(char, char)] = &[
    ('c', 'с'),
    ('g', 'п'),
    ('b', 'и'),
    ('j', 'о'),
    ('r', 'к'),
    ('x', 'ч'),
];

#[derive(Debug, PartialEq)]
pub(crate) struct Step {
    pub(crate) field: usize,
    pub(crate) keys: String,
    pub(crate) documents: [String; 2],
}

struct History {
    state: u32,
    field: usize,
    documents: [String; 2],
    steps: Vec<Step>,
    last_reverse_before_space: Option<bool>,
    last_repair: Option<(usize, bool)>,
}

impl History {
    // Use the high bits, with identical arithmetic on x86 and 64-bit hosts.
    fn pick(&mut self, limit: usize) -> usize {
        self.state = self.state.wrapping_mul(1664525).wrapping_add(1013904223);
        (self.state >> 16) as usize % limit
    }

    fn word(&mut self, count: usize) -> (String, String) {
        (0..count)
            .map(|_| LETTERS[self.pick(LETTERS.len())])
            .unzip()
    }

    // Every checkpoint has a collapsed selection at the end of the active field.
    fn edit(&mut self, keys: &str, remove: usize, insert: &str) {
        let doc = &mut self.documents[self.field];
        for _ in 0..remove {
            doc.pop().expect("fixture underflow");
        }
        doc.push_str(insert);
        self.steps.push(Step {
            field: self.field,
            keys: keys.to_owned(),
            documents: self.documents.clone(),
        });
    }

    fn switch(&mut self) {
        self.field ^= 1;
        self.edit("@", 0, "");
    }

    fn correct(&mut self) {
        self.edit(WORD, 0, WORD);
        self.edit("_", WORD.len(), "список ");
    }

    fn manual(&mut self) {
        let length = 2 + self.pick(8);
        let (typed, mapped) = self.word(length);
        self.edit(&typed, 0, &typed);
        self.edit("K", length, &mapped);
        let before = match self.last_reverse_before_space {
            None => self.pick(2) == 0,
            Some(previous) => !previous,
        };
        self.last_reverse_before_space = Some(before);
        if before {
            self.edit("Z", length, &typed);
            self.edit("_", 0, " ");
        } else {
            self.edit("_", 0, " ");
            self.edit("Z", length + 1, &format!("{typed} "));
        }
    }

    fn repair(&mut self) {
        let position = match self.last_repair {
            None => self.pick(WORD.len()),
            Some((0, _)) => 1 + self.pick(WORD.len() - 1),
            Some(_) => 0,
        };
        let (prefix, rest) = WORD.split_at(position);
        let count = 1 + self.pick(3);
        let (mut noise, _) = self.word(count);
        if rest.starts_with(noise.as_str()) {
            // Even a one-key deletion must repair a mistake.
            noise.replace_range(..1, "x");
        }
        let wrong = format!("{prefix}{noise}");
        self.edit(&wrong, 0, &wrong);
        self.edit(&"-".repeat(count), count, "");
        self.edit(rest, 0, rest);
        self.edit("_", WORD.len(), "список ");
        let escape = match self.last_repair {
            None => self.pick(2) == 0,
            Some((_, escape)) => !escape,
        };
        self.last_repair = Some((position, escape));
        self.edit(if escape { "E" } else { "Z" }, WORD.len() + 1, "cgbcjr ");
    }

    fn interrupt(&mut self) {
        let (prefix, rest) = WORD.split_at(1 + self.pick(WORD.len() - 1));
        self.edit(prefix, 0, prefix);
        self.switch();
        self.correct();
        self.switch();
        self.edit(rest, 0, rest);
        self.edit("_", 0, " ");
        self.correct();
    }

    fn navigate(&mut self) {
        // Insert inside a protected word. The position of x witnesses the cursor motion.
        let distance = 2 + self.pick(4);
        let mut changed = String::from("hello ");
        self.edit("hello_", 0, &changed);
        changed.insert(changed.len() - distance, 'x');
        let keys = format!("{}x{}", "<".repeat(distance), ">".repeat(distance));
        self.edit(&keys, 6, &changed);
    }
}

pub(crate) fn generate(seed: u16) -> Vec<Step> {
    let mut h = History {
        state: u32::from(seed),
        field: 0,
        documents: [String::new(), String::new()],
        steps: Vec::new(),
        last_reverse_before_space: None,
        last_repair: None,
    };
    // Keep both documents and the actual focus across rounds. The second round
    // covers the other side of Space, the other undo command and the other
    // Backspace path (empty mark vs. a surviving prefix).
    for _ in 0..2 {
        let mut episodes = [
            History::manual,
            History::repair,
            History::interrupt,
            History::navigate,
        ];
        for end in (1..episodes.len()).rev() {
            episodes.swap(end, h.pick(end + 1));
        }
        for episode in episodes {
            if h.pick(2) == 0 {
                h.switch();
            }
            episode(&mut h);
        }
        // Prove correction is still live in both fields, then revisit the first one.
        h.correct();
        h.switch();
        h.correct();
        h.switch();
    }
    h.steps
}
