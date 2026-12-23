use henka_core::error::CoreError;
use henka_core::model::{ConvertRequest, Settings};
use henka_core::planner::PlanOptions;
use std::process::ExitCode;

fn usage() -> &'static str {
    "Henka core harness (offline conversion engine)\n\
\n\
Usage:\n\
  henka version\n\
  henka detect <file> [--name <display-name>]\n\
  henka targets <input-format> [--animated] [--lossless] [--pages N]\n\
  henka plan <input-format> <output-format> [--animated] [--lossless] [--pages N] [--operation extract]\n\
  henka convert <input-file> <output-file> --from <fmt> --to <fmt> [options]\n\
      [--animated] [--pages N] [--name <display-name>] [--job-id <id>]\n\
      [--settings <json>] [--operation extract]\n\
  henka list <archive-file> [--name <display-name>] [--limit N]\n\
  henka media-args <request.json>\n\
  henka validate <file> <expected-format> [--name <display-name>]\n\
  henka prepare-html <input-file> <input-format> <display-name> <output-html>\n\
\n\
Outputs JSON on stdout. Exit code 0 on success, 1 on conversion/validation failure, 2 on usage error."
}

fn flag_value(args: &[String], flag: &str) -> Option<String> {
    args.iter().position(|a| a == flag).and_then(|i| args.get(i + 1).cloned())
}

fn has_flag(args: &[String], flag: &str) -> bool {
    args.iter().any(|a| a == flag)
}

fn print_json<T: serde::Serialize>(value: &T) {
    println!("{}", serde_json::to_string_pretty(value).unwrap_or_else(|_| "{}".into()));
}

fn parse_u32(args: &[String], flag: &str, default: u32) -> u32 {
    flag_value(args, flag).and_then(|v| v.parse().ok()).unwrap_or(default)
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(cmd) = args.first().map(|s| s.as_str()) else {
        eprintln!("{}", usage());
        return ExitCode::from(2);
    };
    match cmd {
        "version" | "--version" => {
            println!("henka-core {}", henka_core::version());
            ExitCode::SUCCESS
        }
        "detect" => {
            let Some(file) = args.get(1) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let name = flag_value(&args, "--name");
            let detected = henka_core::detect(file, name.as_deref());
            print_json(&detected);
            ExitCode::SUCCESS
        }
        "targets" => {
            let Some(input) = args.get(1) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let targets = henka_core::targets_for(
                input,
                has_flag(&args, "--animated"),
                has_flag(&args, "--lossless"),
                parse_u32(&args, "--pages", 1),
            );
            print_json(&targets);
            ExitCode::SUCCESS
        }
        "plan" => {
            let (Some(input), Some(output)) = (args.get(1), args.get(2)) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let opts = PlanOptions {
                animated: has_flag(&args, "--animated"),
                lossless: has_flag(&args, "--lossless"),
                pages: parse_u32(&args, "--pages", 1),
                operation: flag_value(&args, "--operation"),
            };
            let plan = henka_core::plan(input, output, &opts);
            print_json(&plan);
            ExitCode::SUCCESS
        }
        "convert" => {
            let (Some(input), Some(output)) = (args.get(1), args.get(2)) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let (Some(from), Some(to)) = (flag_value(&args, "--from"), flag_value(&args, "--to")) else {
                eprintln!("--from and --to are required");
                return ExitCode::from(2);
            };
            let settings: Settings = match flag_value(&args, "--settings") {
                Some(raw) => match serde_json::from_str(&raw) {
                    Ok(s) => s,
                    Err(e) => {
                        eprintln!("Invalid --settings JSON: {e}");
                        return ExitCode::from(2);
                    }
                },
                None => Settings::default(),
            };
            let request = ConvertRequest {
                job_id: flag_value(&args, "--job-id").unwrap_or_else(|| "cli".into()),
                input_path: input.clone(),
                output_path: output.clone(),
                input_format: from,
                output_format: to,
                settings,
                display_name: flag_value(&args, "--name").unwrap_or_else(|| {
                    std::path::Path::new(input)
                        .file_name()
                        .and_then(|s| s.to_str())
                        .unwrap_or("file")
                        .to_string()
                }),
                operation: flag_value(&args, "--operation"),
                animated: has_flag(&args, "--animated"),
                pages: parse_u32(&args, "--pages", 1),
            };
            let outcome = henka_core::convert(&request);
            print_json(&outcome);
            if outcome.success {
                ExitCode::SUCCESS
            } else {
                ExitCode::from(1)
            }
        }
        "list" => {
            let Some(file) = args.get(1) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let name = flag_value(&args, "--name").unwrap_or_else(|| {
                std::path::Path::new(file)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("archive")
                    .to_string()
            });
            let limit = parse_u32(&args, "--limit", 500) as usize;
            match henka_core::list_archive_safe(file, &name, limit) {
                Ok(listing) => {
                    print_json(&listing);
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    print_json(&e);
                    ExitCode::from(1)
                }
            }
        }
        "media-args" => {
            let Some(path) = args.get(1) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let raw = match std::fs::read_to_string(path) {
                Ok(r) => r,
                Err(e) => {
                    eprintln!("Cannot read request JSON: {e}");
                    return ExitCode::from(2);
                }
            };
            let request: ConvertRequest = match serde_json::from_str(&raw) {
                Ok(r) => r,
                Err(e) => {
                    eprintln!("Invalid request JSON: {e}");
                    return ExitCode::from(2);
                }
            };
            match henka_core::media::media_arguments(&request) {
                Ok(result) => {
                    print_json(&result);
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    print_json(&e);
                    ExitCode::from(1)
                }
            }
        }
        "validate" => {
            let (Some(file), Some(expected)) = (args.get(1), args.get(2)) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            let name = flag_value(&args, "--name");
            match henka_core::validate_output(file, expected, name.as_deref()) {
                Ok(v) => {
                    print_json(&v);
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    print_json(&e);
                    ExitCode::from(1)
                }
            }
        }
        "prepare-html" => {
            let (Some(input), Some(fmt), Some(name), Some(out)) = (args.get(1), args.get(2), args.get(3), args.get(4)) else {
                eprintln!("{}", usage());
                return ExitCode::from(2);
            };
            match henka_core::prepare_html_document(input, fmt, name, out) {
                Ok(v) => {
                    print_json(&v);
                    ExitCode::SUCCESS
                }
                Err(e) => {
                    print_json(&e);
                    ExitCode::from(1)
                }
            }
        }
        other => {
            eprintln!("Unknown command '{other}'");
            eprintln!("{}", usage());
            let _ = CoreError::invalid_input(other);
            ExitCode::from(2)
        }
    }
}
