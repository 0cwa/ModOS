// SPDX-License-Identifier: AGPL-3.0-or-later

use std::{env, fs, process::ExitCode};

use sepatch::PolicyDb;

fn verify(data: &[u8]) -> Result<(), String> {
    let mut warnings = Vec::new();
    let policy = PolicyDb::from_raw(data, &mut warnings)
        .map_err(|error| format!("cannot parse compiled policy: {error}; {warnings:?}"))?;
    let daemon = policy
        .get_type_id("msd_daemon")
        .ok_or("missing msd_daemon")?;
    let gadget = policy
        .get_type_id("vendor_hal_usb_qti")
        .ok_or("missing vendor_hal_usb_qti")?;
    let su = policy.get_type_id("su");

    for (class_name, required) in [
        ("process", &["signal", "sigstop"][..]),
        ("dir", &["search"][..]),
        ("file", &["read"][..]),
        ("lnk_file", &["read"][..]),
    ] {
        let class = policy
            .get_class_id(class_name)
            .ok_or_else(|| format!("missing class {class_name}"))?;
        for &permission_name in required {
            let permission = policy
                .get_perm_id(class, permission_name)
                .ok_or_else(|| format!("missing permission {class_name}.{permission_name}"))?;
            if !policy.has_allow_rule(daemon, gadget, class, permission) {
                return Err(format!(
                    "missing direct MSD gadget grant {class_name}.{permission_name}"
                ));
            }
        }
        if let Some(su) = su {
            for permission in policy.all_perms(class) {
                if policy.has_allow_rule(daemon, su, class, permission) {
                    return Err(format!("unexpected direct MSD grant to su:{class_name}"));
                }
            }
        }
    }
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let [path] = args.as_slice() else {
        eprintln!("usage: check-msd-policy <compiled-policy>");
        return ExitCode::FAILURE;
    };
    match fs::read(path)
        .map_err(|error| format!("cannot read compiled policy: {error}"))
        .and_then(|data| verify(&data))
    {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("check-msd-policy: {error}");
            ExitCode::FAILURE
        }
    }
}
