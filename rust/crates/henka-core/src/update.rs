//! In-app update evaluation.
//!
//! The Flutter layer only fetches the public GitHub Releases feed over HTTPS. All version
//! comparison, release selection, asset/link validation and note preparation happens here in
//! Rust so the same rules can be tested without a network or an Android device.

use crate::error::{CoreError, CoreResult};
use serde::{Deserialize, Serialize};
use serde_json::Value;

/// Only releases and assets under this repository are accepted.
pub const REPO: &str = "beyondreasonn/Henka";
const DOWNLOAD_PREFIX: &str = "https://github.com/beyondreasonn/Henka/releases/download/";
const MAX_NOTES_CHARS: usize = 4000;
const MAX_ASSETS: usize = 64;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Version {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub prerelease: Option<String>,
}

fn compare_prerelease(a: &str, b: &str) -> std::cmp::Ordering {
    use std::cmp::Ordering;
    let mut left = a.split('.');
    let mut right = b.split('.');
    loop {
        match (left.next(), right.next()) {
            (None, None) => return Ordering::Equal,
            (None, Some(_)) => return Ordering::Less,
            (Some(_), None) => return Ordering::Greater,
            (Some(x), Some(y)) => {
                let xn = x.chars().all(|c| c.is_ascii_digit());
                let yn = y.chars().all(|c| c.is_ascii_digit());
                let ord = match (xn, yn) {
                    (true, true) => x.parse::<u64>().unwrap_or(u64::MAX).cmp(&y.parse::<u64>().unwrap_or(u64::MAX)),
                    (true, false) => Ordering::Less,
                    (false, true) => Ordering::Greater,
                    (false, false) => x.cmp(y),
                };
                if ord != Ordering::Equal {
                    return ord;
                }
            }
        }
    }
}

impl Ord for Version {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        use std::cmp::Ordering;
        (self.major, self.minor, self.patch)
            .cmp(&(other.major, other.minor, other.patch))
            .then_with(|| match (&self.prerelease, &other.prerelease) {
                (None, None) => Ordering::Equal,
                (None, Some(_)) => Ordering::Greater,
                (Some(_), None) => Ordering::Less,
                (Some(a), Some(b)) => compare_prerelease(a, b),
            })
    }
}

impl PartialOrd for Version {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Version {
    pub fn parse(raw: &str) -> Option<Version> {
        let text = raw.trim();
        let text = text.strip_prefix('v').or_else(|| text.strip_prefix('V')).unwrap_or(text);
        // Build metadata is ignored for precedence.
        let text = text.split('+').next().unwrap_or(text);
        let (core, pre) = match text.split_once('-') {
            Some((c, p)) => (c, Some(p)),
            None => (text, None),
        };
        if let Some(p) = pre {
            if p.is_empty() || p.len() > 64 {
                return None;
            }
            if !p.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-') {
                return None;
            }
        }
        let mut parts = core.split('.');
        let major = parts.next()?.parse::<u64>().ok()?;
        let minor = parts.next()?.parse::<u64>().ok()?;
        let patch = parts.next()?.parse::<u64>().ok()?;
        if parts.next().is_some() {
            return None;
        }
        // Reject signs/whitespace accepted by u64::from_str edge cases.
        if core.starts_with('+') || core.contains(char::is_whitespace) {
            return None;
        }
        Some(Version {
            major,
            minor,
            patch,
            prerelease: pre.map(str::to_string),
        })
    }

    pub fn normalized(raw: &str) -> Option<String> {
        let v = Version::parse(raw)?;
        let mut out = format!("{}.{}.{}", v.major, v.minor, v.patch);
        if let Some(pre) = &v.prerelease {
            out.push('-');
            out.push_str(pre);
        }
        Some(out)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct UpdateDecision {
    /// "update_available" or "up_to_date".
    pub status: String,
    pub current_version: String,
    pub latest_version: Option<String>,
    pub latest_tag: Option<String>,
    pub update_available: bool,
    pub release_notes: String,
    pub release_url: Option<String>,
    pub download_url: Option<String>,
    pub download_name: Option<String>,
    pub checksum_url: Option<String>,
    pub apk_size: Option<u64>,
    pub published_at: Option<String>,
    pub message: String,
}

fn sanitize_tag(tag: &str) -> Option<String> {
    let tag = tag.trim();
    if tag.is_empty() || tag.len() > 64 {
        return None;
    }
    if !tag.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-')) {
        return None;
    }
    Some(tag.to_string())
}

fn valid_download_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix(DOWNLOAD_PREFIX) else {
        return false;
    };
    !rest.is_empty()
        && !url.chars().any(|c| c.is_whitespace() || c.is_control())
        && !rest.contains("..")
        && !url.contains('\\')
}

fn valid_release_url(url: &str, tag: &str) -> bool {
    let expected = format!("https://github.com/{REPO}/releases/tag/{tag}");
    url == expected
}

fn truncate_notes(raw: &str) -> String {
    let cleaned: String = raw.replace("\r\n", "\n").replace('\r', "\n");
    let cleaned = cleaned.trim();
    if cleaned.chars().count() <= MAX_NOTES_CHARS {
        return cleaned.to_string();
    }
    let mut out: String = cleaned.chars().take(MAX_NOTES_CHARS).collect();
    out.push('…');
    out
}

struct AssetInfo {
    name: String,
    url: String,
    size: Option<u64>,
}

fn parse_assets(value: &Value) -> Vec<AssetInfo> {
    let Some(list) = value.get("assets").and_then(Value::as_array) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for item in list.iter().take(MAX_ASSETS) {
        let name = item.get("name").and_then(Value::as_str).unwrap_or("").trim();
        let url = item.get("browser_download_url").and_then(Value::as_str).unwrap_or("").trim();
        if name.is_empty() || !valid_download_url(url) {
            continue;
        }
        let size = item.get("size").and_then(Value::as_u64).filter(|s| *s > 0);
        out.push(AssetInfo {
            name: name.to_string(),
            url: url.to_string(),
            size,
        });
    }
    out
}

fn pick_apk(assets: &[AssetInfo]) -> Option<&AssetInfo> {
    let apks: Vec<&AssetInfo> = assets
        .iter()
        .filter(|a| a.name.to_ascii_lowercase().ends_with(".apk"))
        .collect();
    if apks.is_empty() {
        return None;
    }
    apks.iter()
        .find(|a| a.name.to_ascii_lowercase().contains("arm64"))
        .copied()
        .or_else(|| apks.first().copied())
}

fn pick_checksum<'a>(assets: &'a [AssetInfo], apk_name: &str) -> Option<&'a AssetInfo> {
    let candidate = format!("{apk_name}.sha256");
    assets
        .iter()
        .find(|a| a.name.eq_ignore_ascii_case(&candidate))
        .or_else(|| {
            assets
                .iter()
                .find(|a| a.name.to_ascii_lowercase().ends_with(".sha256"))
        })
}

/// Evaluate a GitHub Releases API payload against the installed version.
///
/// Rules:
/// - draft and prerelease entries are ignored;
/// - tags must be valid semantic versions (`v0.2.0` or `0.2.0`);
/// - the highest stable version wins;
/// - a release is offered only when it is newer than the installed version;
/// - the APK download link (and optional checksum) must be an HTTPS asset URL under the
///   official repository, otherwise it is omitted instead of exposing an unverified link.
pub fn evaluate_releases(current_version: &str, releases: &[Value]) -> CoreResult<UpdateDecision> {
    let current = Version::parse(current_version).ok_or_else(|| {
        CoreError::invalid_input(format!("Installed version '{current_version}' is not a valid semantic version."))
    })?;
    let current_text = Version::normalized(current_version).unwrap_or_else(|| current_version.to_string());

    let mut best: Option<(Version, &Value)> = None;
    for release in releases {
        if release.get("draft").and_then(Value::as_bool).unwrap_or(false) {
            continue;
        }
        if release.get("prerelease").and_then(Value::as_bool).unwrap_or(false) {
            continue;
        }
        let Some(tag) = release.get("tag_name").and_then(Value::as_str) else {
            continue;
        };
        let Some(version) = Version::parse(tag) else {
            continue;
        };
        if version.prerelease.is_some() {
            continue;
        }
        match &best {
            Some((best_version, _)) if best_version >= &version => {}
            _ => best = Some((version, release)),
        }
    }

    let Some((latest, release)) = best else {
        return Ok(UpdateDecision {
            status: "up_to_date".into(),
            current_version: current_text,
            latest_version: None,
            latest_tag: None,
            update_available: false,
            release_notes: String::new(),
            release_url: None,
            download_url: None,
            download_name: None,
            checksum_url: None,
            apk_size: None,
            published_at: None,
            message: "No published stable releases were found.".into(),
        });
    };

    let tag_raw = release.get("tag_name").and_then(Value::as_str).unwrap_or("");
    let tag = sanitize_tag(tag_raw).unwrap_or_default();
    let latest_version = Version::normalized(tag_raw).unwrap_or_else(|| format!("{}.{}.{}", latest.major, latest.minor, latest.patch));
    let update_available = latest > current;
    let notes = truncate_notes(release.get("body").and_then(Value::as_str).unwrap_or(""));
    let api_url = release.get("html_url").and_then(Value::as_str).unwrap_or("");
    let constructed = format!("https://github.com/{REPO}/releases/tag/{tag}");
    let release_url = if valid_release_url(api_url, &tag) {
        Some(api_url.to_string())
    } else if !tag.is_empty() {
        Some(constructed)
    } else {
        None
    };
    let published = release
        .get("published_at")
        .and_then(Value::as_str)
        .filter(|s| s.len() <= 40)
        .map(str::to_string);
    let assets = parse_assets(release);
    let apk = pick_apk(&assets);
    let (download_url, download_name, checksum_url, apk_size) = match apk {
        Some(asset) => {
            let checksum = pick_checksum(&assets, &asset.name).map(|a| a.url.clone());
            (
                Some(asset.url.clone()),
                Some(asset.name.clone()),
                checksum,
                asset.size,
            )
        }
        None => (None, None, None, None),
    };
    let status = if update_available { "update_available" } else { "up_to_date" };
    let message = if update_available {
        if download_url.is_some() {
            "A newer release is available on GitHub.".into()
        } else {
            "A newer release is available, but it has no verified APK asset; open the release page.".into()
        }
    } else {
        "You're using the latest version.".into()
    };

    Ok(UpdateDecision {
        status: status.into(),
        current_version: current_text,
        latest_version: Some(latest_version),
        latest_tag: if tag.is_empty() { None } else { Some(tag) },
        update_available,
        release_notes: notes,
        release_url,
        download_url,
        download_name,
        checksum_url,
        apk_size,
        published_at: published,
        message,
    })
}

/// Parse a releases JSON array from text and evaluate it.
pub fn evaluate_releases_json(current_version: &str, releases_json: &str) -> CoreResult<UpdateDecision> {
    let value: Value = serde_json::from_str(releases_json)
        .map_err(|e| CoreError::invalid_input(format!("GitHub returned invalid JSON: {e}")))?;
    let list = value
        .as_array()
        .ok_or_else(|| CoreError::invalid_input("GitHub releases response was not a JSON array."))?;
    evaluate_releases(current_version, list)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn release(tag: &str, draft: bool, pre: bool, assets: Value) -> Value {
        json!({
            "tag_name": tag,
            "name": format!("Henka {tag}"),
            "draft": draft,
            "prerelease": pre,
            "published_at": "2026-12-25T10:00:00Z",
            "html_url": format!("https://github.com/beyondreasonn/Henka/releases/tag/{tag}"),
            "body": "## What's new\n- Faster conversions\n- Update checker",
            "assets": assets
        })
    }

    fn good_assets() -> Value {
        json!([
            {
                "name": "Henka-0.3.0-arm64-release.apk",
                "browser_download_url": "https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk",
                "size": 53100000u64
            },
            {
                "name": "Henka-0.3.0-arm64-release.apk.sha256",
                "browser_download_url": "https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk.sha256",
                "size": 80
            }
        ])
    }

    #[test]
    fn parses_and_orders_versions() {
        assert!(Version::parse("0.10.0") > Version::parse("0.9.9"));
        assert!(Version::parse("v0.2.0") == Version::parse("0.2.0+build7"));
        assert!(Version::parse("1.0.0") > Version::parse("1.0.0-rc.1"));
        assert!(Version::parse("1.0.0-beta.2") < Version::parse("1.0.0-rc.1"));
        assert!(Version::parse("1.0.0-rc.2") < Version::parse("1.0.0-rc.10"));
        assert!(Version::parse("not-a-version").is_none());
        assert!(Version::parse("1.2").is_none());
        assert!(Version::parse("1.2.3.4").is_none());
    }

    #[test]
    fn offers_newer_release_with_verified_links() {
        let releases = vec![
            release("v0.2.0", false, false, json!([])),
            release("v0.5.0", true, false, good_assets()),
            release("v0.4.0-rc.1", false, true, good_assets()),
            release("v0.3.0", false, false, good_assets()),
        ];
        let d = evaluate_releases("0.2.0", &releases).unwrap();
        assert!(d.update_available);
        assert_eq!(d.status, "update_available");
        assert_eq!(d.latest_version.as_deref(), Some("0.3.0"));
        assert_eq!(d.latest_tag.as_deref(), Some("v0.3.0"));
        assert_eq!(d.download_name.as_deref(), Some("Henka-0.3.0-arm64-release.apk"));
        assert_eq!(
            d.download_url.as_deref(),
            Some("https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk")
        );
        assert!(d.checksum_url.unwrap().ends_with(".apk.sha256"));
        assert_eq!(d.apk_size, Some(53_100_000));
        assert!(d.release_notes.contains("Update checker"));
        assert_eq!(d.release_url.as_deref(), Some("https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0"));
    }

    #[test]
    fn up_to_date_when_installed_is_current_or_newer() {
        let releases = vec![release("v0.2.0", false, false, good_assets())];
        let d = evaluate_releases("0.2.0", &releases).unwrap();
        assert!(!d.update_available);
        assert_eq!(d.status, "up_to_date");
        assert_eq!(d.latest_version.as_deref(), Some("0.2.0"));
        let dev = evaluate_releases("0.4.0", &releases).unwrap();
        assert!(!dev.update_available);
        assert_eq!(dev.latest_version.as_deref(), Some("0.2.0"));
    }

    #[test]
    fn ignores_untrusted_download_urls_but_keeps_release_page() {
        let assets = json!([
            {
                "name": "Henka-0.3.0-arm64.apk",
                "browser_download_url": "http://evil.example/Henka-0.3.0-arm64.apk",
                "size": 100
            },
            {
                "name": "Henka-0.3.0-arm64.apk",
                "browser_download_url": "https://github.com/someone/else/releases/download/v0.3.0/Henka.apk",
                "size": 100
            }
        ]);
        let releases = vec![release("v0.3.0", false, false, assets)];
        let d = evaluate_releases("0.2.0", &releases).unwrap();
        assert!(d.update_available);
        assert!(d.download_url.is_none());
        assert!(d.download_name.is_none());
        assert!(d.release_url.as_deref().unwrap().starts_with("https://github.com/beyondreasonn/Henka/releases/tag/"));
    }

    #[test]
    fn malformed_and_empty_release_feed_is_safe() {
        let empty = evaluate_releases("0.2.0", &[]).unwrap();
        assert!(!empty.update_available);
        assert!(empty.latest_version.is_none());
        assert!(empty.message.contains("No published"));
        let malformed = vec![json!({"tag_name": 7}), json!({"draft": false}), json!("junk")];
        assert!(!evaluate_releases("0.2.0", &malformed).unwrap().update_available);
        assert_eq!(evaluate_releases("bogus", &[]).unwrap_err().code, "INVALID_INPUT");
        assert_eq!(evaluate_releases_json("0.2.0", "{}").unwrap_err().code, "INVALID_INPUT");
        assert_eq!(evaluate_releases_json("0.2.0", "not json").unwrap_err().code, "INVALID_INPUT");
    }

    #[test]
    fn truncates_long_release_notes() {
        let mut r = release("v0.3.0", false, false, good_assets());
        r["body"] = Value::String("a".repeat(6000));
        let d = evaluate_releases("0.2.0", &[r]).unwrap();
        assert_eq!(d.release_notes.chars().count(), MAX_NOTES_CHARS + 1);
        assert!(d.release_notes.ends_with('…'));
    }

    #[test]
    fn construct_release_url_when_api_field_is_foreign() {
        let mut r = release("v0.3.0", false, false, good_assets());
        r["html_url"] = Value::String("https://evil.example/release".into());
        let d = evaluate_releases("0.2.0", &[r]).unwrap();
        assert_eq!(d.release_url.as_deref(), Some("https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0"));
    }
}
