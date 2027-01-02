//! Compile with rustc --edition=2024. Output is synthetic fixture data only.
mod history;

fn main() {
    let input = std::env::args().nth(1).unwrap_or_default();
    let seed = if input.is_empty() {
        let run: u64 = std::env::var("GITHUB_RUN_ID").unwrap().parse().unwrap();
        (run % 65536) as u16
    } else {
        let Ok(value) = input.parse::<u16>() else {
            panic!("history_seed must be a decimal number from 0 to 65535");
        };
        value
    };
    let steps = history::generate(seed);
    println!("{seed}\t{}", steps.len());
    for step in steps {
        // Prefix both suffixes so even the empty string survives TSV readers.
        let [a, b] = step.documents;
        println!("{}\t{}\t:{a}\t:{b}", step.field, step.keys);
    }
}

#[cfg(test)]
mod tests {
    use super::history::generate;

    #[test]
    fn bounded_reproducible_histories() {
        for seed in 0..=u16::MAX {
            let steps = generate(seed);
            assert_eq!(steps, generate(seed));
            assert!((26..=30).contains(&steps.len()));
            let mut field = 0;
            let mut docs = [String::new(), String::new()];
            let mut seen = String::new();
            for step in steps {
                assert!((1..=12).contains(&step.keys.len()));
                assert!(step.keys.chars().all(|c| "cgbjrxheloKZE_-<>@".contains(c)));
                if step.keys == "@" {
                    field ^= 1;
                    assert_eq!(step.documents, docs);
                }
                if step.keys.starts_with('-') {
                    let wrong = docs[field].rsplit(' ').next().unwrap();
                    assert!(!"cgbcjr".starts_with(wrong));
                }
                assert_eq!(step.field, field);
                assert_eq!(step.documents[1 - field], docs[1 - field]);
                docs = step.documents;
                seen.push_str(&step.keys);
            }
            assert!("KZ_-<>@".chars().all(|c| seen.contains(c)));
            assert!(docs.iter().all(|doc| doc.ends_with("список ")));
        }
    }
}
