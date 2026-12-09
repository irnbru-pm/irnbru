// One approval channel per install. A grant is scoped to a formula, input pin
// and URL. Redirects also carry the original input URL.
use crate::Result;
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeSet, fs, io::{BufRead, Read}, path::{Path, PathBuf},
    sync::{Arc, Mutex, atomic::{AtomicUsize, Ordering}},
};

#[derive(Clone, Debug, Eq, PartialEq, Ord, PartialOrd, Serialize, Deserialize)]
pub(crate) struct Input {
    pub url: String,
    pub pin: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origin: Option<String>,
}

impl Input {
    pub fn new(url: &reqwest::Url, pin: &str) -> Self {
        Self { url: super::homebrew::review_url(url), pin: pin.into(), origin: None }
    }
}

pub(super) struct Gate {
    output: PathBuf,
    package: String,
    primary: String,
    sequence: Arc<AtomicUsize>,
    allowed: Mutex<BTreeSet<Input>>,
}

impl Gate {
    pub fn new(output: &Path, package: &str, primary: &str, sequence: Arc<AtomicUsize>, known: Vec<Input>) -> Self {
        Self { output: output.into(), package: package.into(), primary: primary.into(), sequence,
               allowed: Mutex::new(known.into_iter().collect()) }
    }

    pub fn approve(&self, inputs: Vec<Input>) -> Result<()> {
        let mut allowed = self.allowed.lock().map_err(|_| "download approval interrupted")?;
        let missing: BTreeSet<_> = inputs.into_iter().filter(|item| !allowed.contains(item)).collect();
        if missing.is_empty() { return Ok(()); }
        let offer = serde_json::json!({"package": self.package, "sha256": self.primary, "limit": 0, "inputs": missing});
        confirm(&self.output, &self.sequence, &offer)?;
        allowed.extend(missing);
        Ok(())
    }
}

pub(super) fn confirm(output: &Path, sequence: &AtomicUsize, offer: &serde_json::Value) -> Result<()> {
    let bytes = serde_json::to_vec(offer)?;
    if bytes.len() > 4 << 20 { return Err("download review exceeds message budget".into()); }
    let index = sequence.fetch_add(1, Ordering::Relaxed);
    let tmp = output.join("download-review.tmp");
    fs::write(&tmp, bytes)?;
    fs::rename(tmp, output.join(format!("download-review-{index}.json")))?;
    let mut reply = String::new();
    std::io::stdin().lock().take((4 << 20) + 1).read_line(&mut reply)?;
    if !reply.ends_with('\n') || serde_json::from_str::<serde_json::Value>(&reply)? != *offer {
        return Err("download approval does not match request".into());
    }
    Ok(())
}
