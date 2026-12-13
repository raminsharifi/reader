//! Smart compute address parser and OpenSSH / HTTP security hardening.
//!
//! Parses user-entered compute targets into:
//! - [`ComputeTarget::LocalHardware`] ("No CUDA — Use local Mac / Linux hardware")
//! - [`ComputeTarget::DirectHttp`] (`http://...` or `https://...` private speech servers)
//! - [`ComputeTarget::RemoteCudaSsh`] (`user@host`, `host:2222`, `ssh://...`, IPv6, `~/.ssh/config` aliases)
//!
//! Enforces strict validation against OpenSSH option injection (`-oProxyCommand=...`),
//! shell metacharacters, control/NUL bytes, whitespace, and embedded HTTP credentials.

use std::fmt;
use std::net::Ipv6Addr;
use std::path::{Path, PathBuf};
use std::str::FromStr;

use serde::{Deserialize, Serialize};
use thiserror::Error;
use url::Url;

/// Shell metacharacters explicitly banned in any SSH user, host, or path token.
pub const SHELL_METACHARACTERS: &[char] = &[
    ';', '|', '&', '$', '`', '<', '>', '(', ')', '\\', '\'', '"', '*', '?', '!', '~', '{', '}',
    '#',
];

/// Errors returned when parsing or validating a compute target or SSH address.
#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum TargetParseError {
    #[error("Compute target address must not be empty.")]
    Empty,

    #[error("Token `{token}` must not start with '-' (OpenSSH option injection blocked).")]
    LeadingHyphen { token: String },

    #[error("Input contains disallowed NUL or control characters.")]
    ControlCharacter,

    #[error("Input contains disallowed whitespace.")]
    Whitespace,

    #[error("Input contains disallowed shell metacharacter `{ch}`.")]
    ShellMetacharacter { ch: char },

    #[error("Unsupported URL scheme `{scheme}` (expected ssh://, http://, or https://).")]
    UnsupportedScheme { scheme: String },

    #[error("Enter a valid HTTP or HTTPS speech backend URL such as https://reader.example.ts.net.")]
    InvalidHttpUrl,

    #[error("HTTP/HTTPS speech backend URLs must not include embedded credentials.")]
    EmbeddedCredentials,

    #[error("HTTP/HTTPS speech backend URLs must not include query parameters or fragments.")]
    QueryOrFragmentNotAllowed,

    #[error("SSH URLs must not include a path, query, fragment, or password.")]
    InvalidSshUrl,

    #[error("Invalid SSH username `{user}`.")]
    InvalidSshUser { user: String },

    #[error("Invalid SSH host `{host}`.")]
    InvalidSshHost { host: String },

    #[error("Invalid port `{port}` (must be an integer in 1..=65535).")]
    InvalidPort { port: String },

    #[error("Invalid SSH identity file path.")]
    InvalidIdentityFile,

    #[error("Invalid remote runtime hint path.")]
    InvalidRuntimeHint,

    #[error("Invalid session identifier (must be non-empty ASCII hex).")]
    InvalidSessionId,
}

/// Validated remote SSH destination for automatic CUDA bootstrap and loopback tunneling.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SshTarget {
    /// Optional SSH login username (passed via explicit `-l <user>`).
    pub user: Option<String>,
    /// Validated hostname, `~/.ssh/config` alias, IPv4 literal, or unbracketed IPv6 literal.
    pub host: String,
    /// Optional custom SSH port (`1..=65535`, passed via explicit `-p <port>`).
    pub port: Option<u16>,
    /// Optional SSH private key file (`-i <identity_file>`).
    pub identity_file: Option<PathBuf>,
    /// Optional hint to a remote `audio.cpp` runtime or Python `.venv` directory.
    pub remote_runtime_hint: Option<String>,
}

/// Selected speech compute destination for Phonon Desktop Reader.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ComputeTarget {
    /// No CUDA — run speech synthesis on local Mac or Linux hardware.
    #[default]
    LocalHardware,
    /// Connect directly to an already-running HTTP/HTTPS `audio.cpp` or Phonon speech server.
    DirectHttp { base_url: String },
    /// Automatically SSH into a CUDA machine, bootstrap the CUDA server, tunnel, and clean up.
    RemoteCudaSsh(SshTarget),
}

/// Alias for UI preference wiring.
pub type ComputePreference = ComputeTarget;

impl ComputeTarget {
    /// Parse a raw address string into a [`ComputeTarget`].
    ///
    /// - Empty string `""` maps to [`ComputeTarget::LocalHardware`].
    /// - `http://...` and `https://...` map to [`ComputeTarget::DirectHttp`].
    /// - `ssh://...`, `user@host`, `host:port`, IPv6, and SSH host aliases map to
    ///   [`ComputeTarget::RemoteCudaSsh`].
    /// - Any leading `-`, NUL/control characters, whitespace, or shell metacharacters are rejected.
    pub fn parse(input: &str) -> Result<Self, TargetParseError> {
        if input.is_empty() {
            return Ok(Self::LocalHardware);
        }
        check_raw_safety(input, false)?;

        if let Some((scheme, _rest)) = input.split_once("://") {
            let lower = scheme.to_ascii_lowercase();
            return match lower.as_str() {
                "http" | "https" => {
                    let base_url = parse_direct_http_url(input)?;
                    Ok(Self::DirectHttp { base_url })
                }
                "ssh" => Ok(Self::RemoteCudaSsh(SshTarget::parse(input)?)),
                _ => Err(TargetParseError::UnsupportedScheme { scheme: lower }),
            };
        }

        Ok(Self::RemoteCudaSsh(SshTarget::parse(input)?))
    }

    /// Parse interactive UI preferences where outer whitespace around a text box is trimmed
    /// and disabling CUDA selects [`ComputeTarget::LocalHardware`].
    pub fn from_user_choice(use_cuda: bool, raw_address: &str) -> Result<Self, TargetParseError> {
        if !use_cuda {
            return Ok(Self::LocalHardware);
        }
        let trimmed = raw_address.trim();
        if trimmed.is_empty() {
            return Ok(Self::LocalHardware);
        }
        Self::parse(trimmed)
    }

    /// Re-validate an existing [`ComputeTarget`] (for example after deserializing from disk).
    pub fn validate(&self) -> Result<(), TargetParseError> {
        match self {
            Self::LocalHardware => Ok(()),
            Self::DirectHttp { base_url } => {
                let normalized = parse_direct_http_url(base_url)?;
                if normalized != *base_url {
                    // Still structurally valid even if trailing slash differed, as long as URL passes.
                }
                Ok(())
            }
            Self::RemoteCudaSsh(ssh) => ssh.validate(),
        }
    }

    /// Human-readable label for UI status banners.
    pub fn display_label(&self) -> String {
        match self {
            Self::LocalHardware => "Local Hardware".to_string(),
            Self::DirectHttp { base_url } => base_url.clone(),
            Self::RemoteCudaSsh(ssh) => ssh.display_address(),
        }
    }
}

impl FromStr for ComputeTarget {
    type Err = TargetParseError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        Self::parse(s)
    }
}

impl SshTarget {
    /// Create a validated [`SshTarget`] from an SSH address or `ssh://` URI.
    pub fn parse(input: &str) -> Result<Self, TargetParseError> {
        if input.is_empty() {
            return Err(TargetParseError::Empty);
        }
        check_raw_safety(input, true)?;

        if let Some((scheme, _)) = input.split_once("://") {
            if !scheme.eq_ignore_ascii_case("ssh") {
                return Err(TargetParseError::UnsupportedScheme {
                    scheme: scheme.to_ascii_lowercase(),
                });
            }
            return Self::parse_ssh_url(input);
        }

        // Reject multiple '@' symbols.
        let mut at_parts = input.split('@');
        let first = at_parts.next().unwrap_or_default();
        let (user_opt, host_port_part) = match (at_parts.next(), at_parts.next()) {
            (None, _) => (None, first),
            (Some(rest), None) => {
                if first.is_empty() {
                    return Err(TargetParseError::InvalidSshUser {
                        user: String::new(),
                    });
                }
                validate_ssh_user(first)?;
                (Some(first.to_string()), rest)
            }
            (Some(_), Some(_)) => {
                return Err(TargetParseError::InvalidSshHost {
                    host: input.to_string(),
                });
            }
        };

        if host_port_part.is_empty() {
            return Err(TargetParseError::InvalidSshHost {
                host: String::new(),
            });
        }

        let (host, port) = parse_ssh_host_and_port(host_port_part)?;
        let target = Self {
            user: user_opt,
            host,
            port,
            identity_file: None,
            remote_runtime_hint: None,
        };
        target.validate()?;
        Ok(target)
    }

    fn parse_ssh_url(input: &str) -> Result<Self, TargetParseError> {
        let parsed = Url::parse(input).map_err(|_| TargetParseError::InvalidSshUrl)?;
        if parsed.scheme() != "ssh" {
            return Err(TargetParseError::UnsupportedScheme {
                scheme: parsed.scheme().to_string(),
            });
        }
        if parsed.password().is_some()
            || parsed.query().is_some()
            || parsed.fragment().is_some()
            || (!parsed.path().is_empty() && parsed.path() != "/")
        {
            return Err(TargetParseError::InvalidSshUrl);
        }

        // Reject `ssh://@host` (empty username before `@`).
        if let Some(after_scheme) = input.strip_prefix("ssh://").or_else(|| {
            if input.len() >= 6 && input[..6].eq_ignore_ascii_case("ssh://") {
                Some(&input[6..])
            } else {
                None
            }
        }) && after_scheme.starts_with('@')
        {
            return Err(TargetParseError::InvalidSshUser {
                user: String::new(),
            });
        }

        let user = if parsed.username().is_empty() {
            None
        } else {
            let u = parsed.username();
            validate_ssh_user(u)?;
            Some(u.to_string())
        };

        let raw_host = parsed.host_str().ok_or(TargetParseError::InvalidSshUrl)?;
        let unbracketed = raw_host
            .strip_prefix('[')
            .and_then(|s| s.strip_suffix(']'))
            .unwrap_or(raw_host);
        validate_ssh_host(unbracketed)?;

        if let Some(p) = parsed.port()
            && p == 0
        {
            return Err(TargetParseError::InvalidPort {
                port: "0".to_string(),
            });
        }

        let target = Self {
            user,
            host: unbracketed.to_string(),
            port: parsed.port(),
            identity_file: None,
            remote_runtime_hint: None,
        };
        target.validate()?;
        Ok(target)
    }

    /// Attach a custom SSH private key path (`-i <identity_file>`), validating safety.
    pub fn with_identity_file(mut self, path: impl Into<PathBuf>) -> Result<Self, TargetParseError> {
        let path_buf = path.into();
        validate_identity_file(&path_buf)?;
        self.identity_file = Some(path_buf);
        Ok(self)
    }

    /// Attach an optional remote `audio.cpp` or Python environment path hint, validating safety.
    pub fn with_remote_runtime_hint(
        mut self,
        hint: impl Into<String>,
    ) -> Result<Self, TargetParseError> {
        let hint_str = hint.into();
        validate_runtime_hint(&hint_str)?;
        self.remote_runtime_hint = Some(hint_str);
        Ok(self)
    }

    /// Validate every field of [`SshTarget`], defending against unsafe struct construction
    /// or tampered serialized configuration files.
    pub fn validate(&self) -> Result<(), TargetParseError> {
        if let Some(ref user) = self.user {
            validate_ssh_user(user)?;
        }
        validate_ssh_host(&self.host)?;
        if let Some(0) = self.port {
            return Err(TargetParseError::InvalidPort {
                port: "0".to_string(),
            });
        }
        if let Some(ref identity) = self.identity_file {
            validate_identity_file(identity)?;
        }
        if let Some(ref hint) = self.remote_runtime_hint {
            validate_runtime_hint(hint)?;
        }
        Ok(())
    }

    /// Append hardened connection identity flags (`-p`, `-i`, `-l`) to an OpenSSH `Command`
    /// argument vector, BEFORE `--` and `<host>`.
    pub fn push_connection_option_args(&self, args: &mut Vec<String>) -> Result<(), TargetParseError> {
        self.validate()?;
        if let Some(port) = self.port {
            args.push("-p".to_string());
            args.push(port.to_string());
        }
        if let Some(ref identity) = self.identity_file {
            let id_str = identity
                .to_str()
                .ok_or(TargetParseError::InvalidIdentityFile)?;
            args.push("-i".to_string());
            args.push(id_str.to_string());
        }
        if let Some(ref user) = self.user {
            args.push("-l".to_string());
            args.push(user.clone());
        }
        Ok(())
    }

    /// Format canonical display string (e.g. `ubuntu@10.0.0.5:2222` or `user@[::1]:2222`).
    pub fn display_address(&self) -> String {
        let host_fmt = if self.host.contains(':') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        };
        match (&self.user, self.port) {
            (Some(u), Some(p)) => format!("{u}@{host_fmt}:{p}"),
            (Some(u), None) => format!("{u}@{host_fmt}"),
            (None, Some(p)) => format!("{host_fmt}:{p}"),
            (None, None) => host_fmt,
        }
    }
}

impl fmt::Display for SshTarget {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.display_address())
    }
}

impl FromStr for SshTarget {
    type Err = TargetParseError;

    fn from_str(s: &str) -> Result<Self, Self::Err> {
        Self::parse(s)
    }
}

/// Normalize and strictly validate an HTTP or HTTPS speech backend URL,
/// matching `normalize_backend` in `backend/desktop_reader/speech.py`.
///
/// - Trims leading/trailing whitespace; returns `Ok("")` if empty.
/// - Rejects any internal whitespace, non-`http`/`https` schemes, missing hostnames,
///   embedded `user`/`password` credentials, query strings, and URL fragments.
/// - Strips trailing `/` from the URL path.
pub fn normalize_backend(value: &str) -> Result<String, TargetParseError> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return Ok(String::new());
    }
    parse_direct_http_url(trimmed)
}

/// Strictly validate a non-empty HTTP/HTTPS backend URL without trimming whitespace.
pub fn parse_direct_http_url(value: &str) -> Result<String, TargetParseError> {
    if value.is_empty() {
        return Err(TargetParseError::InvalidHttpUrl);
    }
    check_raw_safety(value, false)?;

    let parsed = Url::parse(value).map_err(|_| TargetParseError::InvalidHttpUrl)?;
    let scheme = parsed.scheme();
    if scheme != "http" && scheme != "https" {
        return Err(TargetParseError::UnsupportedScheme {
            scheme: scheme.to_string(),
        });
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(TargetParseError::EmbeddedCredentials);
    }
    if value.contains(&format!("{scheme}://@")) {
        return Err(TargetParseError::EmbeddedCredentials);
    }
    if parsed.query().is_some() || parsed.fragment().is_some() {
        return Err(TargetParseError::QueryOrFragmentNotAllowed);
    }
    let host = parsed
        .host_str()
        .filter(|h| !h.is_empty())
        .ok_or(TargetParseError::InvalidHttpUrl)?;
    let unbracketed_host = host
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host);
    if unbracketed_host.starts_with('-') {
        return Err(TargetParseError::LeadingHyphen {
            token: unbracketed_host.to_string(),
        });
    }

    // Reject explicit `:0` port in raw input.
    if parsed.port() == Some(0) {
        return Err(TargetParseError::InvalidPort {
            port: "0".to_string(),
        });
    }

    let authority = match parsed.port() {
        Some(port) => format!("{host}:{port}"),
        None => host.to_string(),
    };
    let clean_path = parsed.path().trim_end_matches('/');
    Ok(format!("{scheme}://{authority}{clean_path}"))
}

/// Validate a hex-only session ID before interpolating into remote paths or safety sweeps.
pub fn validate_hex_session_id(session_id: &str) -> Result<(), TargetParseError> {
    if session_id.is_empty()
        || session_id.len() > 64
        || !session_id.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(TargetParseError::InvalidSessionId);
    }
    Ok(())
}

fn check_raw_safety(value: &str, check_leading_hyphen: bool) -> Result<(), TargetParseError> {
    if check_leading_hyphen && value.starts_with('-') {
        return Err(TargetParseError::LeadingHyphen {
            token: value.to_string(),
        });
    }
    for ch in value.chars() {
        if ch == '\0' || ch.is_control() {
            return Err(TargetParseError::ControlCharacter);
        }
        if ch.is_whitespace() {
            return Err(TargetParseError::Whitespace);
        }
        if SHELL_METACHARACTERS.contains(&ch) {
            return Err(TargetParseError::ShellMetacharacter { ch });
        }
    }
    Ok(())
}

fn validate_ssh_user(user: &str) -> Result<(), TargetParseError> {
    if user.is_empty() {
        return Err(TargetParseError::InvalidSshUser {
            user: String::new(),
        });
    }
    check_raw_safety(user, true)?;
    if !user
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
    {
        return Err(TargetParseError::InvalidSshUser {
            user: user.to_string(),
        });
    }
    Ok(())
}

fn validate_ssh_host(host: &str) -> Result<(), TargetParseError> {
    if host.is_empty() {
        return Err(TargetParseError::InvalidSshHost {
            host: String::new(),
        });
    }
    check_raw_safety(host, true)?;

    // Either a valid IPv6 literal (e.g. `::1`, `2001:db8::1`) or a DNS/IPv4/ssh_config host name.
    if host.contains(':') {
        if Ipv6Addr::from_str(host).is_err() {
            return Err(TargetParseError::InvalidSshHost {
                host: host.to_string(),
            });
        }
        return Ok(());
    }

    if host == "."
        || host == ".."
        || host.contains("..")
        || !host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
    {
        return Err(TargetParseError::InvalidSshHost {
            host: host.to_string(),
        });
    }
    Ok(())
}

fn parse_ssh_host_and_port(host_port: &str) -> Result<(String, Option<u16>), TargetParseError> {
    check_raw_safety(host_port, true)?;

    if let Some(after_open) = host_port.strip_prefix('[') {
        let (ipv6_str, remainder) =
            after_open
                .split_once(']')
                .ok_or_else(|| TargetParseError::InvalidSshHost {
                    host: host_port.to_string(),
                })?;
        if ipv6_str.is_empty() || Ipv6Addr::from_str(ipv6_str).is_err() {
            return Err(TargetParseError::InvalidSshHost {
                host: host_port.to_string(),
            });
        }
        validate_ssh_host(ipv6_str)?;
        if remainder.is_empty() {
            return Ok((ipv6_str.to_string(), None));
        }
        let port_str = remainder
            .strip_prefix(':')
            .ok_or_else(|| TargetParseError::InvalidSshHost {
                host: host_port.to_string(),
            })?;
        let port = parse_port(port_str)?;
        return Ok((ipv6_str.to_string(), Some(port)));
    }

    // Bare IPv6 address without brackets (contains 2+ colons, no port suffix).
    let colon_count = host_port.chars().filter(|&c| c == ':').count();
    if colon_count >= 2 {
        validate_ssh_host(host_port)?;
        return Ok((host_port.to_string(), None));
    }

    if let Some((h, p_str)) = host_port.split_once(':') {
        validate_ssh_host(h)?;
        let port = parse_port(p_str)?;
        Ok((h.to_string(), Some(port)))
    } else {
        validate_ssh_host(host_port)?;
        Ok((host_port.to_string(), None))
    }
}

fn parse_port(port_str: &str) -> Result<u16, TargetParseError> {
    if port_str.is_empty() || !port_str.bytes().all(|b| b.is_ascii_digit()) {
        return Err(TargetParseError::InvalidPort {
            port: port_str.to_string(),
        });
    }
    let port: u16 = port_str
        .parse()
        .map_err(|_| TargetParseError::InvalidPort {
            port: port_str.to_string(),
        })?;
    if port == 0 {
        return Err(TargetParseError::InvalidPort {
            port: port_str.to_string(),
        });
    }
    Ok(port)
}

fn validate_identity_file(path: &Path) -> Result<(), TargetParseError> {
    let s = path
        .to_str()
        .filter(|s| !s.is_empty())
        .ok_or(TargetParseError::InvalidIdentityFile)?;
    if s.starts_with('-') {
        return Err(TargetParseError::LeadingHyphen {
            token: s.to_string(),
        });
    }
    if s.chars().any(|c| c == '\0' || c.is_control()) {
        return Err(TargetParseError::ControlCharacter);
    }
    Ok(())
}

fn validate_runtime_hint(hint: &str) -> Result<(), TargetParseError> {
    if hint.is_empty() {
        return Err(TargetParseError::InvalidRuntimeHint);
    }
    if hint.starts_with('-') {
        return Err(TargetParseError::LeadingHyphen {
            token: hint.to_string(),
        });
    }
    for ch in hint.chars() {
        if ch == '\0' || ch.is_control() {
            return Err(TargetParseError::ControlCharacter);
        }
        if SHELL_METACHARACTERS.contains(&ch) {
            return Err(TargetParseError::ShellMetacharacter { ch });
        }
    }
    Ok(())
}
