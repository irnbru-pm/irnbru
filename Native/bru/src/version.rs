// Adapted from Homebrew's Version and PkgVersion comparisons (BSD-2-Clause).
// Copyright (c) 2009-present, Homebrew contributors. See the Homebrew notice in the root LICENSE.
use std::{cmp::Ordering, sync::LazyLock};

pub(crate) fn compare_packages(left: &str, right: &str) -> Ordering {
    fn split(version: &str) -> (&str, &str) {
        version
            .rsplit_once('_')
            .filter(|(_, r)| !r.is_empty() && r.bytes().all(|b| b.is_ascii_digit()))
            .unwrap_or((version, "0"))
    }
    let (left, lr) = split(left);
    let (right, rr) = split(right);
    compare(left, right).then_with(|| number(lr, rr))
}

fn number(left: &str, right: &str) -> Ordering {
    let left = left.trim_start_matches('0');
    let right = right.trim_start_matches('0');
    left.len().cmp(&right.len()).then_with(|| left.cmp(right))
}

#[derive(Clone, Copy)]
enum Token<'a> {
    Null,
    Numeric(&'a str),
    Text(&'a str, Option<usize>),
}
impl Token<'_> {
    fn compare(self, other: Self) -> Ordering {
        use Ordering::*;
        use Token::*;
        match (self, other) {
            (Null, Null) => Equal,
            (Numeric(a), Numeric(b)) => number(a, b),
            (Null, Numeric(b)) => number("0", b),
            (Numeric(a), Null) => number(a, "0"),
            (Numeric(_), Text(..)) => Greater,
            (Text(..), Numeric(_)) => Less,
            (Null, Text(_, Some(0..=3))) => Greater,
            (Text(_, Some(0..=3)), Null) => Less,
            (Null, Text(..)) => Less,
            (Text(..), Null) => Greater,
            (Text(a, Some(x)), Text(b, Some(y))) if x == y => {
                fn revision(s: &str) -> &str {
                    s.find(|c: char| c.is_ascii_digit())
                        .map_or("0", |i| &s[i..])
                }
                number(revision(a), revision(b))
            }
            (Text(_, Some(x)), Text(_, Some(y))) if x < 4 || y < 4 => x.cmp(&y),
            (Text(a, _), Text(b, _)) => a.cmp(b),
        }
    }
}

fn tokens(version: &str) -> Vec<Token<'_>> {
    static PATTERN: LazyLock<regex::Regex> = LazyLock::new(|| {
        regex::Regex::new(
        r"(?i)(alpha[0-9]*|a[0-9]+)|(beta[0-9]*|b[0-9]+)|(pre[0-9]*)|(rc[0-9]*)|(p[0-9]*)|(.post[0-9]+)|([0-9]+)|([a-z]+)"
    ).unwrap()
    });
    PATTERN
        .captures_iter(version)
        .map(|captures| {
            let (kind, value) = (1..=8)
                .find_map(|i| captures.get(i).map(|m| (i, m.as_str())))
                .unwrap();
            match kind {
                7 => Token::Numeric(value),
                8 => Token::Text(value, None),
                _ => Token::Text(value, Some(kind - 1)),
            }
        })
        .collect()
}

fn compare(left: &str, right: &str) -> Ordering {
    use Ordering::*;
    if left == right {
        return Equal;
    }
    let head = |s: &str| s == "HEAD" || s.starts_with("HEAD-");
    if head(left) || head(right) {
        return head(left).cmp(&head(right));
    }
    let left = tokens(left);
    let right = tokens(right);
    let max = left.len().max(right.len());
    let (mut l, mut r) = (0, 0);
    while l < max {
        let a = left.get(l).copied().unwrap_or(Token::Null);
        let b = right.get(r).copied().unwrap_or(Token::Null);
        let order = a.compare(b);
        if order == Equal {
            l += 1;
            r += 1;
        } else if matches!(a, Token::Numeric(_)) && !matches!(b, Token::Numeric(_)) {
            if a.compare(Token::Null) == Greater {
                return Greater;
            }
            l += 1;
        } else if !matches!(a, Token::Numeric(_)) && matches!(b, Token::Numeric(_)) {
            if b.compare(Token::Null) == Greater {
                return Less;
            }
            r += 1;
        } else {
            return order;
        }
    }
    Equal
}

#[cfg(test)]
mod tests {
    use super::*;

    // Literal comparison cases from Homebrew/test/version_spec.rb (BSD-2-Clause).
    #[test]
    fn homebrew_comparison_corpus() {
        let cases: Vec<(String, i8, String)> =
            serde_json::from_str(include_str!("../tests/fixtures/homebrew-versions.json")).unwrap();
        for (a, expected, b) in cases {
            assert_eq!(compare(&a, &b) as i8, expected, "{a} vs {b}");
            assert_eq!(compare(&b, &a) as i8, -expected, "{b} vs {a}");
        }
    }

    #[test]
    fn homebrew_version_ordering() {
        for (a, b) in [
            ("1.9", "1.10"),
            ("1.2.3alpha4", "1.2.3beta2"),
            ("1.2.3beta2", "1.2.3pre1"),
            ("1.2.3pre1", "1.2.3rc1"),
            ("1.2.3rc1", "1.2.3"),
            ("1.2.3", "1.2.3-p34"),
            ("1.2.3", "1.2.3.post1"),
            ("1.2.3", "1.2.3a"),
            ("1.0_9", "1.0_10"),
            ("1.0_99", "1.1"),
            ("1.0alpha9", "1.0alpha10"),
            ("1.0", "HEAD"),
            (
                "1.0.9999999999999999999999999",
                "1.0.10000000000000000000000000",
            ),
        ] {
            assert_eq!(compare_packages(a, b), Ordering::Less, "{a} < {b}");
            assert_eq!(compare_packages(b, a), Ordering::Greater, "{b} > {a}");
        }
        for (a, b) in [
            ("0.1", "0.1.0"),
            ("1.01", "1.1"),
            ("1.0_0", "1.0"),
            ("1.2.3alpha4", "1.2.3A4"),
            ("1.2.3beta2", "1.2.3B2"),
            ("1.2.3rc1", "1.2.3RC1"),
            ("1.2.3-p34", "1.2.3-P34"),
            ("HEAD-abc", "HEAD-def"),
        ] {
            assert_eq!(compare_packages(a, b), Ordering::Equal, "{a} == {b}");
        }
    }
}
