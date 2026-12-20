//! Offline helper: translate console shader containers (.cdxil) to host DXIL
//! and write the bytes, so an optimized translation can be tested as a
//! shader replacement without the game.
//!
//! - `emit_dxil <in.cdxil> <out.dxil>` translates one file.
//! - `emit_dxil --bundle <in_dir> <out_dir>` translates every `.cdxil` of a
//!   dump into `<out_dir>/<stem>.dxil`, skipping the `-mask` variants (the
//!   engine makes those itself from the shader it keeps).
//!
//! `LARP_SHADER_OPT=<n>` selects the optimizer pass mask (see
//! `emit::shader_opt`); the effective mask is printed first.
//! `LARP_EMIT_NVIDIA=1` assumes an NVIDIA wave32 host (the game's RTX path)
//! instead of the generic default.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};

fn one(src: &Path, out: &Path) -> Result<(usize, usize), String> {
    let bytes = std::fs::read(src).map_err(|e| format!("read: {e}"))?;
    let host = larp_shader::emit::translate(&bytes).map_err(|e| format!("{e:?}"))?;
    std::fs::write(out, &host.dxil).map_err(|e| format!("write: {e}"))?;
    Ok((bytes.len(), host.dxil.len()))
}

fn main() {
    if std::env::var_os("LARP_EMIT_NVIDIA").is_some() {
        larp_shader::emit::set_host_amd(false);
        larp_shader::emit::set_host_nvidia(true);
        larp_shader::emit::set_host_max_wave(32);
    }
    let mask = larp_shader::emit::shader_opt();
    println!("LARP_SHADER_OPT effective mask: {mask} ({mask:#x})");
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 4 && args[1] == "--bundle" {
        let in_dir = PathBuf::from(&args[2]);
        let out_dir = PathBuf::from(&args[3]);
        std::fs::create_dir_all(&out_dir).expect("out dir");
        let mut inputs: Vec<PathBuf> = std::fs::read_dir(&in_dir)
            .expect("read in dir")
            .filter_map(|e| e.ok().map(|e| e.path()))
            .filter(|p| {
                p.extension().is_some_and(|x| x == "cdxil")
                    && p.file_name()
                        .and_then(|n| n.to_str())
                        .is_some_and(|n| !n.contains('-'))
            })
            .collect();
        inputs.sort();
        println!("bundle: {} files", inputs.len());
        let next = AtomicUsize::new(0);
        let done = AtomicUsize::new(0);
        let results: Mutex<Vec<(String, Result<(usize, usize), String>)>> = Mutex::new(Vec::new());
        let workers = 8usize;
        std::thread::scope(|scope| {
            for _ in 0..workers {
                scope.spawn(|| loop {
                    let i = next.fetch_add(1, Ordering::Relaxed);
                    let Some(src) = inputs.get(i) else { break };
                    let stem = src.file_stem().and_then(|s| s.to_str()).unwrap_or("?");
                    let out = out_dir.join(format!("{stem}.dxil"));
                    let r = one(src, &out);
                    results
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push((stem.to_owned(), r));
                    let n = done.fetch_add(1, Ordering::Relaxed) + 1;
                    if n % 250 == 0 {
                        println!("  {n}/{}", inputs.len());
                    }
                });
            }
        });
        let mut results = results.into_inner().unwrap_or_else(|e| e.into_inner());
        results.sort_by(|a, b| a.0.cmp(&b.0));
        let mut ok = 0usize;
        let mut err = 0usize;
        let mut in_bytes = 0usize;
        let mut out_bytes = 0usize;
        let mut errors = Vec::new();
        for (stem, r) in &results {
            match r {
                Ok((a, b)) => {
                    ok += 1;
                    in_bytes += a;
                    out_bytes += b;
                }
                Err(e) => {
                    err += 1;
                    if errors.len() < 25 {
                        errors.push(format!("{stem}: {e}"));
                    }
                }
            }
        }
        println!(
            "bundle done (mask {mask}): {ok} translated, {err} refused; dxil {out_bytes} bytes (cdxil {in_bytes} bytes)"
        );
        for e in errors {
            println!("  refused {e}");
        }
        if err != 0 {
            std::process::exit(1);
        }
        return;
    }
    if args.len() != 3 {
        eprintln!("usage: emit_dxil <in.cdxil> <out.dxil> | emit_dxil --bundle <in_dir> <out_dir>");
        std::process::exit(2);
    }
    match one(Path::new(&args[1]), Path::new(&args[2])) {
        Ok((a, b)) => println!("ok {} -> {b} bytes (in {a} bytes)", args[1]),
        Err(e) => {
            eprintln!("refused {}: {e}", args[1]);
            std::process::exit(1);
        }
    }
}
