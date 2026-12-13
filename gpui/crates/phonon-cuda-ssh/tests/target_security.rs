use std::path::Path;

use phonon_cuda_ssh::{
    ComputeTarget, SHELL_METACHARACTERS, SshTarget, TargetParseError, build_master_ssh_args,
    normalize_backend, validate_hex_session_id,
};

#[test]
fn parses_valid_ssh_targets_and_host_aliases() {
    let t1 = ComputeTarget::parse("user@gpu-box").expect("user@gpu-box should parse");
    assert_eq!(
        t1,
        ComputeTarget::RemoteCudaSsh(SshTarget {
            user: Some("user".into()),
            host: "gpu-box".into(),
            port: None,
            identity_file: None,
            remote_runtime_hint: None,
        })
    );

    let t2 = ComputeTarget::parse("cuda_workstation").expect("ssh_config alias should parse");
    assert_eq!(
        t2,
        ComputeTarget::RemoteCudaSsh(SshTarget {
            user: None,
            host: "cuda_workstation".into(),
            port: None,
            identity_file: None,
            remote_runtime_hint: None,
        })
    );

    let t3 = ComputeTarget::parse("ubuntu@10.0.0.5:2222").expect("host:port should parse");
    assert_eq!(
        t3,
        ComputeTarget::RemoteCudaSsh(SshTarget {
            user: Some("ubuntu".into()),
            host: "10.0.0.5".into(),
            port: Some(2222),
            identity_file: None,
            remote_runtime_hint: None,
        })
    );

    let t4 = ComputeTarget::parse("ssh://ubuntu@10.0.0.5:2222").expect("ssh:// URL should parse");
    assert_eq!(t3, t4);

    let t5 = ComputeTarget::parse("gpu.internal.lan:2200").expect("host:2200 should parse");
    assert_eq!(
        t5,
        ComputeTarget::RemoteCudaSsh(SshTarget {
            user: None,
            host: "gpu.internal.lan".into(),
            port: Some(2200),
            identity_file: None,
            remote_runtime_hint: None,
        })
    );
}

#[test]
fn parses_ipv6_ssh_targets_and_strips_brackets_for_openssh_cli() {
    let ssh1 = SshTarget::parse("user@[::1]:2222").expect("bracketed IPv6 should parse");
    assert_eq!(ssh1.user.as_deref(), Some("user"));
    assert_eq!(ssh1.host, "::1");
    assert_eq!(ssh1.port, Some(2222));
    assert_eq!(ssh1.display_address(), "user@[::1]:2222");

    let ssh2 =
        SshTarget::parse("ssh://ubuntu@[2001:db8::42]:22022").expect("ssh:// IPv6 should parse");
    assert_eq!(ssh2.user.as_deref(), Some("ubuntu"));
    assert_eq!(ssh2.host, "2001:db8::42");
    assert_eq!(ssh2.port, Some(22022));

    let ssh3 = SshTarget::parse("user@2001:db8::1").expect("bare IPv6 without port should parse");
    assert_eq!(ssh3.user.as_deref(), Some("user"));
    assert_eq!(ssh3.host, "2001:db8::1");
    assert_eq!(ssh3.port, None);
}

#[test]
fn parses_and_normalizes_direct_http_urls() {
    let t1 = ComputeTarget::parse("https://reader.tailnet.ts.net")
        .expect("tailscale HTTPS URL should parse");
    assert_eq!(
        t1,
        ComputeTarget::DirectHttp {
            base_url: "https://reader.tailnet.ts.net".into()
        }
    );

    let t2 = ComputeTarget::parse("http://127.0.0.1:8765/")
        .expect("loopback HTTP URL should strip trailing slash");
    assert_eq!(
        t2,
        ComputeTarget::DirectHttp {
            base_url: "http://127.0.0.1:8765".into()
        }
    );

    assert_eq!(
        normalize_backend("  https://speech.example.ts.net/prefix/  ").expect("normalize_backend"),
        "https://speech.example.ts.net/prefix"
    );
    assert_eq!(normalize_backend("   ").expect("empty normalize"), "");
    assert_eq!(
        ComputeTarget::parse("").expect("empty target -> LocalHardware"),
        ComputeTarget::LocalHardware
    );
    assert_eq!(
        ComputeTarget::from_user_choice(false, "ubuntu@10.0.0.5").expect("cuda disabled"),
        ComputeTarget::LocalHardware
    );
}

#[test]
fn blocks_openssh_option_injection_and_leading_hyphens() {
    let malicious_inputs = [
        "-oProxyCommand=evil",
        "-oProxyCommand=sh",
        "-Jattacker@evil.com",
        "-F/tmp/evil_config",
        "-lroot@gpu-box",
        "user@-oProxyCommand=evil",
        "user@-gpu-box",
        "ssh://-oProxyCommand=evil",
        "ssh://-oProxyCommand=evil@gpu-box",
        "ssh://user@-oProxyCommand=evil:22",
        "http://-evil.example.com:8000",
    ];

    for bad in malicious_inputs {
        let res = ComputeTarget::parse(bad);
        assert!(
            res.is_err(),
            "Expected leading-hyphen / option injection `{bad}` to be rejected, got {res:?}"
        );
    }

    let base = SshTarget::parse("ubuntu@10.0.0.5").expect("valid base");
    assert!(matches!(
        base.clone().with_identity_file("-oProxyCommand=evil"),
        Err(TargetParseError::LeadingHyphen { .. })
    ));
    assert!(matches!(
        base.with_remote_runtime_hint("-rf /"),
        Err(TargetParseError::LeadingHyphen { .. })
    ));
}

#[test]
fn blocks_whitespace_control_bytes_and_all_shell_metacharacters() {
    let whitespace_cases = [
        " user@gpu-box",
        "user@gpu-box ",
        "user @gpu-box",
        "user@gpu-box -oProxyCommand=evil",
        "user@gpu-box\tfoo",
        "user@gpu-box\nid",
        "user@gpu-box\rid",
        "https://reader.tailnet.ts.net/a b",
    ];
    for bad in whitespace_cases {
        assert!(
            ComputeTarget::parse(bad).is_err(),
            "Expected whitespace/control input `{bad:?}` to be rejected"
        );
    }

    assert!(matches!(
        ComputeTarget::parse("user@gpu\0box"),
        Err(TargetParseError::ControlCharacter)
    ));
    assert!(matches!(
        ComputeTarget::parse("user@gpu\x07box"),
        Err(TargetParseError::ControlCharacter)
    ));

    for &meta in SHELL_METACHARACTERS {
        let forged_host = format!("user@gpu{meta}box");
        assert!(
            ComputeTarget::parse(&forged_host).is_err(),
            "Expected shell metacharacter `{meta}` in host to be rejected"
        );

        let forged_user = format!("us{meta}er@gpubox");
        assert!(
            ComputeTarget::parse(&forged_user).is_err(),
            "Expected shell metacharacter `{meta}` in user to be rejected"
        );
    }

    // Percent-encoded metacharacters in ssh:// URLs must also be blocked.
    assert!(ComputeTarget::parse("ssh://user%20evil@10.0.0.5").is_err());
    assert!(ComputeTarget::parse("ssh://user@10.0.0.5/extra/path").is_err());
    assert!(ComputeTarget::parse("ssh://user:password@10.0.0.5").is_err());
}

#[test]
fn rejects_unsafe_http_urls_and_invalid_ports() {
    let bad_urls = [
        "http://user:secret@reader.tailnet.ts.net",
        "https://token@reader.tailnet.ts.net",
        "https://reader.tailnet.ts.net?api_key=123",
        "https://reader.tailnet.ts.net#section",
        "ftp://reader.tailnet.ts.net",
        "file:///etc/passwd",
        "http://127.0.0.1:0",
        "user@gpu-box:0",
        "user@gpu-box:70000",
        "user@gpu-box:notaport",
    ];

    for bad in bad_urls {
        assert!(
            ComputeTarget::parse(bad).is_err(),
            "Expected unsafe URL or invalid port `{bad}` to be rejected"
        );
    }
}

#[test]
fn builds_hardened_ssh_command_args_with_double_dash_before_host() {
    let target = SshTarget::parse("ubuntu@10.0.0.5:2222")
        .expect("parse target")
        .with_identity_file("/Users/test/.ssh/id_ed25519")
        .expect("valid identity");

    let args = build_master_ssh_args(&target, Path::new("/tmp/phonon-ssh-a1b2c3d4/c.sock"), "deadbeefcafebabe")
        .expect("build args");

    let dd_pos = args
        .iter()
        .position(|a| a == "--")
        .expect("must contain -- separator before host");
    assert_eq!(args[dd_pos + 1], "10.0.0.5");
    assert_eq!(args[dd_pos + 2], "bash");
    assert_eq!(args[dd_pos + 3], "-s");
    assert_eq!(args[dd_pos + 4], "--");
    assert_eq!(args[dd_pos + 5], "deadbeefcafebabe");

    // Explicit -p, -i, -l flags must appear BEFORE `-- <host>`.
    let before_dd = &args[..dd_pos];
    assert!(before_dd.windows(2).any(|w| w == ["-p", "2222"]));
    assert!(
        before_dd
            .windows(2)
            .any(|w| w == ["-i", "/Users/test/.ssh/id_ed25519"])
    );
    assert!(before_dd.windows(2).any(|w| w == ["-l", "ubuntu"]));

    // Tampered struct constructed directly (bypassing parser) is still caught by `validate()`.
    let tampered = SshTarget {
        user: Some("ubuntu".into()),
        host: "-oProxyCommand=evil".into(),
        port: Some(22),
        identity_file: None,
        remote_runtime_hint: None,
    };
    assert!(tampered.validate().is_err());
    assert!(build_master_ssh_args(&tampered, Path::new("/tmp/c.sock"), "deadbeef").is_err());

    assert!(validate_hex_session_id("0123456789abcdef").is_ok());
    assert!(validate_hex_session_id("").is_err());
    assert!(validate_hex_session_id("deadbeef;rm -rf /").is_err());
}
